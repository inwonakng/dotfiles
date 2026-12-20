// Score each query prefix, preferring word starts and adjacent matches. Keep
// the best ending so 'do' in 'dev dotfiles' highlights 'do', not 'd...o'.
function match(query, path) {
  const best = [{ score: 0 }]
  let previous = []
  for (let i = 0; i < path.length; i++) {
    const boundary = !i || /[^a-z0-9]/.test(path[i - 1]), ending = []
    for (let j = Math.min(i, query.length - 1); j >= 0; j--) {
      if (!best[j] || query[j] !== path[i]) continue
      let from = best[j], score = from.score + (boundary ? 6 : 1)
      if (previous[j] && previous[j].score + 9 > score) {
        from = previous[j]
        score = from.score + 9
      }
      ending[j + 1] = { score, pos: i, from }
      if (!best[j + 1] || score > best[j + 1].score) best[j + 1] = ending[j + 1]
    }
    previous = ending
  }
  return best[query.length]
}

function highlight(row, hit) {
  for (; hit.from; hit = hit.from) {
    while (hit.pos < row.offset) row = row.parent
    row.marks.add(hit.pos - row.offset)
  }
}

const kinds = ['host', 'session', 'tab', 'pane']
const fields = [null, 'session_id', 'window_id', 'block_id']

// Retain Rex order and ancestors. Count a match only where it ends, not
// again on every descendant. Tabs hide panes until expanded or searched.
function tree(hosts, { query, expanded, expandAll, current, preferred }) {
  query = query.toLowerCase().replace(/\s/g, '')
  const rows = [], numbered = []
  let wanted = preferred, best, score = -1
  function visit(node, depth, parent, path, host) {
    const { id, directory, status } = node
    // Reserve space for the folder icon without splitting the searchable label.
    const folderAt = directory && directory !== node.label ? node.label.length + 1 : null
    const label = folderAt ? `${node.label}    ${directory}` : node.label
    // Rex encodes an empty Lua table as {}, rather than [].
    const children = Object.values(node.children || {})
    const key = parent ? `${parent.key}/${id}` : host.label
    const row = { key, label, folderAt, kind: kinds[depth], depth, parent, host, status, children,
      branch: children.length > 0, offset: path.length, marks: new Set() }
    if (depth) row.target = { ...parent.target, [fields[depth]]: id }
    if (depth === 1) row.revision = node.revision
    if (depth === 2) {
      row.revision = parent.revision
      if (!preferred && !query && children.some(pane => pane.id === current)) wanted = key
    }
    path += label.toLowerCase()
    const hit = query && match(query, path), direct = hit && hit.pos >= row.offset
    const show = !query || direct || parent?.showChildren
    const expand = expanded.get(key)
    row.showChildren = expand || (show && (depth < 2 || expandAll))
    const index = rows.length
    rows.push(row)
    if (expand ?? (depth !== 2 || expandAll || query)) {
      for (const child of children) visit(child, depth + 1, row, path + ' ', host)
    }
    row.open = rows.length > index + 1
    if (!show && !row.open && key !== preferred) rows.pop()
    else if (direct) {
      highlight(row, hit)
      if (row.target && hit.score > score) { best = index; score = hit.score }
    }
  }
  for (const host of hosts) visit(host, 0, null, '', host)
  let cursor
  rows.forEach((row, i) => {
    if (!row.target) return
    row.number = numbered.push(i)
    if (row.key === wanted) cursor = i
  })
  return { rows, numbered, cursor: cursor ?? best ?? numbered[0] }
}

module.exports = { tree }
