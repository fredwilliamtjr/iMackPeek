/* Bookmark operations shared by the extension and its isolated fixture tests. */
(function (scope) {
  'use strict';
  function rootKind(node) {
    if (node.unmodifiable || node.folderType === 'managed') return null;
    if (node.folderType === 'bookmarks-bar') return 'bar';
    if (node.folderType === 'other' || node.folderType === 'mobile') return 'other';
    if (node.id === '1') return 'bar';
    if (node.id === '2' || node.id === '3') return 'other';
    return null;
  }
  function inspect(tree) {
    const roots = (tree[0]?.children || []).filter(node => rootKind(node));
    const mutable = new Map();
    const protectedIDs = new Set();
    const protectedContainers = new Set();
    const nodes = new Map();
    function collect(node, root, protectedParent = false) {
      nodes.set(node.id, node);
      const protectedNode = protectedParent || !!node.unmodifiable || node.folderType === 'managed';
      if (protectedNode) protectedIDs.add(node.id);
      else if (node !== root) { mutable.set(node.id, node); }
      for (const child of node.children || []) {
        if (collect(child, root, protectedNode) && !protectedNode && node !== root) protectedContainers.add(node.id);
      }
      return protectedNode || protectedContainers.has(node.id);
    }
    for (const root of tree[0]?.children || []) collect(root, root, !roots.includes(root));
    const preferred = {};
    for (const kind of ['bar', 'other']) {
      const candidates = roots.filter(node => rootKind(node) === kind);
      preferred[kind] = candidates.find(node => node.syncing === true) || candidates[0];
    }
    function normalize(node) {
      if (node.unmodifiable || node.folderType === 'managed') return null;
      const result = {id:String(node.id), title:node.title || '', children:[]};
      if (node.url !== undefined) result.url = node.url;
      else result.children = (node.children || []).map(normalize).filter(Boolean);
      return result;
    }
    const snapshot = {bar:[], other:[]};
    for (const root of roots) snapshot[rootKind(root)].push(...(root.children || []).map(normalize).filter(Boolean));
    return {rawTree:tree, roots, mutable, nodes, protectedIDs, protectedContainers, preferred, snapshot};
  }
  function signature(tree) {
    function node(value) { return [value.id, value.title, value.url ?? null, (value.children || []).map(node)]; }
    return JSON.stringify([tree.bar.map(node), tree.other.map(node)]);
  }
  async function readSnapshot(api) { return inspect(await api.getTree()).snapshot; }

  async function applyTree(api, desired, expected) {
    const state = inspect(await api.getTree());
    if (signature(state.snapshot) !== signature(expected)) throw new Error('Os favoritos mudaram durante a sincronização. Tente novamente.');
    const requestedIDs = new Set();
    const desiredNativeIDs = new Set();
    function validate(nodes, depth = 0) {
      if (!Array.isArray(nodes) || depth > 100) throw new Error('A organização dos favoritos é inválida.');
      for (const node of nodes) {
        if (!node || typeof node.id !== 'string' || !node.id || typeof node.title !== 'string' || (node.url !== undefined && (typeof node.url !== 'string' || !node.url))) throw new Error('Um favorito é inválido.');
        if (requestedIDs.has(node.id)) throw new Error('Há IDs duplicados nos favoritos.');
        requestedIDs.add(node.id);
        if (state.protectedIDs.has(node.id) || state.roots.some(root => root.id === node.id)) throw new Error('Favoritos gerenciados ou pastas principais não podem ser alterados.');
        const existing = state.mutable.get(node.id);
        if (existing) {
          if ((existing.url === undefined) !== (node.url === undefined)) throw new Error('O tipo de um favorito mudou. Tente novamente.');
          desiredNativeIDs.add(node.id);
        }
        if (node.url !== undefined && (node.children || []).length) throw new Error('Um link não pode conter favoritos.');
        validate(node.children || [], depth + 1);
      }
    }
    validate(desired.bar); validate(desired.other);
    for (const id of state.protectedContainers) {
      if (!desiredNativeIDs.has(id)) throw new Error('Uma pasta contém favoritos gerenciados e não pode ser removida.');
    }
    for (const kind of ['bar','other']) if (desired[kind].length && !state.preferred[kind]) throw new Error('A pasta principal de favoritos ainda não está disponível.');

    const idMapping = {};
    async function assertUnchanged() {
      const current = await readSnapshot(api);
      const projected = inspect(state.rawTree).snapshot;
      if (signature(current) !== signature(projected)) throw new Error('Os favoritos mudaram durante a sincronização. Tente novamente.');
    }
    // Create/update/move all survivors before deleting parents that no longer exist.
    // Every top-level node uses the preferred root of its category, so the
    // normalized order is exact even when account and local roots coexist.
    async function reconcile(nodes, parentID, rootKindName) {
      const indexes = new Map();
      for (const node of nodes) {
        let native = state.mutable.get(node.id);
        const destination = parentID || state.preferred[rootKindName].id;
        const editableIndex = indexes.get(destination) || 0;
        indexes.set(destination, editableIndex + 1);
        const parent = state.nodes.get(destination);
        const editable = parent.children.filter(child => !state.protectedIDs.has(child.id));
        const anchor = editable[editableIndex];
        const index = anchor ? parent.children.indexOf(anchor) : parent.children.length;
        if (native) {
          const update = {};
          if (native.title !== node.title) update.title = node.title;
          if (node.url !== undefined && native.url !== node.url) update.url = node.url;
          if (Object.keys(update).length) {
            await assertUnchanged();
            const updated = await api.update(native.id, update);
            native.title = updated.title;
            if (updated.url !== undefined) native.url = updated.url;
          }
          const previous = state.nodes.get(native.parentId);
          const currentIndex = previous.children.indexOf(native);
          if (native.parentId !== destination || currentIndex !== index) {
            const oldID = native.id;
            const sameParent = native.parentId === destination;
            await assertUnchanged();
            const moved = await api.move(native.id, {parentId:destination, index});
            previous.children.splice(currentIndex, 1);
            const actualIndex = moved.index ?? (sameParent && index > currentIndex ? index - 1 : index);
            parent.children.splice(actualIndex, 0, native);
            native.parentId = destination;
            if (moved.id !== oldID) {
              state.nodes.delete(oldID); state.mutable.delete(oldID);
              desiredNativeIDs.delete(oldID); desiredNativeIDs.add(moved.id);
              native.id = moved.id;
              state.nodes.set(native.id, native); state.mutable.set(native.id, native);
              for (const child of native.children || []) child.parentId = native.id;
            }
          }
        } else {
          const input = {parentId:destination, index, title:node.title};
          if (node.url !== undefined) input.url = node.url;
          await assertUnchanged();
          native = await api.create(input);
          idMapping[node.id] = native.id;
          native.children = native.children || [];
          parent.children.splice(index, 0, native);
          state.nodes.set(native.id, native);
        }
        idMapping[node.id] = native.id;
        if (node.url === undefined) await reconcile(node.children || [], native.id, rootKindName);
      }
    }
    await reconcile(desired.bar, null, 'bar');
    await reconcile(desired.other, null, 'other');
    // Delete only known leaves/empty folders, deepest first. Native remove()
    // refuses a folder that receives a child after the last snapshot check.
    const deleted = [...state.mutable.keys()].filter(id => !desiredNativeIDs.has(id));
    function depth(id) {
      let node = state.nodes.get(id), result = 0;
      while (node?.parentId) { result++; node = state.nodes.get(node.parentId); }
      return result;
    }
    deleted.sort((a,b) => depth(b)-depth(a));
    for (const id of deleted) {
      const node = state.nodes.get(id);
      if (!node) continue;
      await assertUnchanged();
      if ((node.children || []).length) throw new Error('Os favoritos mudaram durante a sincronização. Tente novamente.');
      await api.remove(id);
      const parent = state.nodes.get(node.parentId);
      parent.children.splice(parent.children.indexOf(node), 1);
      state.nodes.delete(id);
    }
    const actual = await readSnapshot(api);
    function mapped(nodes) { return nodes.map(node => ({...node, id:idMapping[node.id] || node.id, children:mapped(node.children || [])})); }
    const expectedResult = {bar:mapped(desired.bar), other:mapped(desired.other)};
    if (signature(actual) !== signature(expectedResult)) throw new Error('Os favoritos mudaram durante a sincronização. Tente novamente.');
    return {tree:actual, idMapping};
  }
  const exported = {readSnapshot, applyTree};
  scope.IMackPeekBookmarks = exported;
  if (typeof module !== 'undefined') module.exports = exported;
})(globalThis);
