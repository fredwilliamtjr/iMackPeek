const test = require('node:test');
const assert = require('node:assert/strict');
const { readSnapshot, applyTree } = require('../bookmarks.js');

function graph(roots) {
  let next = 100;
  const all = new Map();
  function visit(node, parentId) {
    node = structuredClone(node);
    node.id = String(node.id);
    node.parentId = parentId;
    const children = node.children || [];
    node.children = [];
    all.set(node.id, node);
    for (const child of children) node.children.push(visit(child, node.id));
    return node;
  }
  const root = visit({id:'0', title:'', children: roots});
  const calls = [];
  function detach(node) {
    const parent = all.get(node.parentId);
    parent.children.splice(parent.children.indexOf(node), 1);
  }
  const api = {
    async getTree() { return [structuredClone(root)]; },
    async create(input) {
      calls.push(['create', input]);
      const node = { id: String(next++), title: input.title, parentId: input.parentId, children: [] };
      if (input.url !== undefined) node.url = input.url;
      all.set(node.id, node);
      all.get(input.parentId).children.splice(input.index, 0, node);
      return structuredClone(node);
    },
    async update(id, value) { calls.push(['update', id, value]); Object.assign(all.get(id), value); return structuredClone(all.get(id)); },
    async move(id, input) {
      calls.push(['move', id, input]);
      const node = all.get(id);
      const oldParent = node.parentId;
      const oldIndex = all.get(oldParent).children.indexOf(node);
      let index = input.index;
      if (oldParent === input.parentId && index > oldIndex) index--;
      detach(node); node.parentId = input.parentId;
      all.get(input.parentId).children.splice(index, 0, node);
      node.index = index;
      return structuredClone(node);
    },
    async remove(id) {
      calls.push(['remove', id]);
      const node = all.get(id);
      if ((node.children || []).length) throw new Error('Folder is not empty');
      detach(node); all.delete(id);
    },
    async removeTree(id) {
      calls.push(['removeTree', id]); const node = all.get(id); detach(node);
      function remove(n) { all.delete(n.id); for (const child of n.children) remove(child); }
      remove(node);
    }
  };
  return {api, calls, all};
}
const link = (id, title = id) => ({id, title, url:`https://${title}.test/`, children:[]});

test('normalizes local and account roots without including managed bookmarks', async () => {
  const {api} = graph([
    {id:'1', folderType:'bookmarks-bar', syncing:false, children:[link('10')]},
    {id:'9', folderType:'bookmarks-bar', syncing:true, children:[link('20')]},
    {id:'2', folderType:'other', children:[]},
    {id:'3', folderType:'mobile', children:[link('30')]},
    {id:'4', folderType:'managed', unmodifiable:'managed', children:[link('40')]}
  ]);
  const snapshot = await readSnapshot(api);
  assert.deepEqual(snapshot.bar.map(n => n.id), ['10','20']);
  assert.deepEqual(snapshot.other.map(n => n.id), ['30']);
});

test('preserves native IDs while moving, renaming, removing and ordering through account roots', async () => {
  const {api, calls, all} = graph([
    {id:'1', folderType:'bookmarks-bar', syncing:false, children:[link('10'), link('11')]},
    {id:'9', folderType:'bookmarks-bar', syncing:true, children:[link('20')]},
    {id:'2', folderType:'other', children:[{id:'30', title:'Folder', children:[link('31')]}]},
    {id:'4', folderType:'managed', unmodifiable:'managed', children:[link('40')]}
  ]);
  const before = await readSnapshot(api);
  const desired = {bar:[link('20','renamed'), link('10'), {id:'new-folder', title:'New folder', children:[link('31'), link('new-link')]}], other:[]};
  const result = await applyTree(api, desired, before);
  assert.equal(all.get('10').parentId, '9');
  assert.equal(all.get('20').parentId, '9');
  assert.equal(all.get(result.idMapping['new-folder']).parentId, '9');
  assert.equal(all.get('31').parentId, result.idMapping['new-folder']);
  assert.equal(all.get('20').title, 'renamed');
  assert.equal(all.has('11'), false);
  assert.equal(all.has('30'), false);
  assert.equal(all.has('40'), true);
  assert.ok(!calls.some(call => call[1] === '40' || call[1] === '4'));
  assert.deepEqual(result.tree.bar.map(n => n.id), ['20','10', result.idMapping['new-folder']]);
  assert.equal(result.idMapping['new-link'], '101');
});

test('reorders within a root and rejects stale snapshots before any mutation', async () => {
  const {api, calls, all} = graph([{id:'1', children:[link('10'), link('11')]}, {id:'2', children:[]}]);
  const before = await readSnapshot(api);
  await applyTree(api, {bar:[link('11'), link('10')], other:[]}, before);
  assert.deepEqual(all.get('1').children.map(n => n.id), ['11','10']);
  const mutated = calls.length;
  await assert.rejects(() => applyTree(api, before, before), /mudaram/);
  assert.equal(calls.length, mutated);
});

test('rejects managed IDs and malformed duplicate IDs without partial writes', async () => {
  const {api, calls} = graph([{id:'1', children:[]},{id:'2', children:[]},{id:'4', unmodifiable:'managed', children:[link('40')]}]);
  const before = await readSnapshot(api);
  await assert.rejects(() => applyTree(api, {bar:[link('40')],other:[]}, before), /gerenciad/);
  await assert.rejects(() => applyTree(api, {bar:[link('new'),link('new')],other:[]}, before), /duplicad/);
  assert.equal(calls.length, 0);
});

test('prefers a syncing root for new Other bookmarks and never removes an ancestor of managed nodes', async () => {
  const {api, all, calls} = graph([
    {id:'1',children:[{id:'10',title:'Protected child',children:[{...link('11'),unmodifiable:'managed'}]}]},
    {id:'2',folderType:'other',syncing:false,children:[]},
    {id:'8',folderType:'mobile',syncing:true,children:[]}
  ]);
  const before = await readSnapshot(api);
  await assert.rejects(() => applyTree(api, {bar:[],other:[]}, before), /gerenciad/);
  assert.equal(calls.length, 0);
  const result = await applyTree(api, {bar:before.bar,other:[link('new')]}, before);
  assert.equal(all.get(result.idMapping.new).parentId, '8');
  assert.equal(all.has('11'), true);
});


test('converges interleaved local/account bookmarks to exactly the requested root order', async () => {
  const {api, all} = graph([
    {id:'1',folderType:'bookmarks-bar',syncing:false,children:[link('10'),link('11')]},
    {id:'9',folderType:'bookmarks-bar',syncing:true,children:[link('20')]},
    {id:'2',folderType:'other',syncing:false,children:[link('30')]},
    {id:'8',folderType:'other',syncing:true,children:[link('40')]}
  ]);
  const before = await readSnapshot(api);
  const desired = {bar:[link('11'),link('20'),link('10')],other:[link('40'),link('30')]};
  const result = await applyTree(api, desired, before);
  assert.deepEqual(result.tree, desired);
  assert.deepEqual(all.get('1').children, []);
  assert.deepEqual(all.get('2').children, []);
  assert.deepEqual(all.get('9').children.map(n=>n.id), ['11','20','10']);
  assert.deepEqual(all.get('8').children.map(n=>n.id), ['40','30']);
});

test('maps an ID returned by a native cross-root move before acknowledging the exact tree', async () => {
  const {api, all} = graph([
    {id:'1',folderType:'bookmarks-bar',syncing:false,children:[link('10')]},
    {id:'9',folderType:'bookmarks-bar',syncing:true,children:[]},
    {id:'2',children:[]}
  ]);
  const nativeMove = api.move;
  api.move = async (id, destination) => {
    const moved = await nativeMove(id, destination);
    if (id === '10') {
      const node = all.get(id); all.delete(id); node.id = '900'; all.set('900', node); moved.id = '900';
    }
    return moved;
  };
  const before = await readSnapshot(api);
  const result = await applyTree(api, before, before);
  assert.equal(result.idMapping['10'], '900');
  assert.deepEqual(result.tree.bar, [link('900','10')]);
});


test('aborts before deletion when a browser edit adds a descendant during an earlier operation', async () => {
  const {api, all, calls} = graph([{id:'1',children:[{id:'10',title:'Removed folder',children:[link('11')]}]},{id:'2',children:[]}]);
  const before = await readSnapshot(api);
  const create = api.create;
  api.create = async input => {
    const result = await create(input);
    const external = {...link('999','external'),parentId:'10'};
    all.set('999',external); all.get('10').children.push(external);
    return result;
  };
  await assert.rejects(() => applyTree(api,{bar:[link('new')],other:[]},before), /mudaram/);
  assert.equal(all.has('999'),true);
  assert.equal(all.has('11'),true);
  assert.equal(all.has('10'),true);
  assert.ok(!calls.some(call=>call[0]==='removeTree'));
});

test('removes expected leaves bottom-up and lets native remove reject a folder that gains a child at the last moment', async () => {
  const {api, all, calls} = graph([{id:'1',children:[{id:'10',title:'Removed folder',children:[link('11')]}]},{id:'2',children:[]}]);
  const before = await readSnapshot(api);
  const remove = api.remove;
  api.remove = async id => {
    if (id==='10') {
      const external = {...link('999','external'),parentId:'10'};
      all.set('999',external); all.get('10').children.push(external);
    }
    return remove(id);
  };
  await assert.rejects(() => applyTree(api,{bar:[],other:[]},before));
  assert.equal(all.has('999'),true);
  assert.equal(all.has('10'),true);
  assert.equal(all.has('11'),false);
  assert.ok(!calls.some(call=>call[0]==='removeTree'));
});
