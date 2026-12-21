// Interactive example for the manual. All session data comes from the sample table.
(() => {
  const demo = document.getElementById('sort-demo')
  const controls = demo.querySelector('.sort-controls')
  const thenBy = controls.querySelector('select')
  const headers = [...demo.querySelectorAll('th')]
  const names = headers.map(header => header.textContent)
  const body = demo.querySelector('tbody')
  const rows = [...body.rows]
  const scanned = names.indexOf('Scanned')
  const initial = column => ({ column, direction: column === scanned ? -1 : 1 })
  let keys = [initial(scanned)]

  function sort(column, extend) {
    const current = keys.find(key => key.column === column)
    if (current && (extend || current === keys[0])) current.direction *= -1
    else if (extend) keys.push(initial(column))
    else keys = [initial(column)]
    render()
  }

  function render() {
    rows.sort((a, b) => {
      for (const { column, direction } of keys) {
        const result = a.cells[column].textContent.localeCompare(b.cells[column].textContent)
        if (result) return result * direction
      }
      return a.cells[0].textContent.localeCompare(b.cells[0].textContent)
    })
    body.append(...rows)

    thenBy.replaceChildren(new Option('Choose…', ''))
    headers.forEach((header, column) => {
      const rank = keys.findIndex(key => key.column === column)
      const arrow = rank < 0 ? '' : keys[rank].direction === 1 ? '↑' : '↓'
      header.querySelector('span').textContent = rank < 0 ? '' : arrow + (rank + 1)
      if (rank === 0) header.setAttribute('aria-sort', keys[0].direction === 1 ? 'ascending' : 'descending')
      else header.removeAttribute('aria-sort')
      if (rank < 0) thenBy.add(new Option(names[column], column))
    })
    thenBy.disabled = keys.length === headers.length
    demo.querySelector('[role=status]').textContent = keys.map(({ column, direction }) => {
      const labels = column === scanned ? ['newest first', 'oldest first'] : ['descending', 'ascending']
      return names[column] + ' · ' + labels[direction === 1 ? 1 : 0]
    }).join(' → ')
  }

  headers.forEach((header, column) => {
    const button = document.createElement('button')
    button.type = 'button'
    const indicator = document.createElement('span')
    indicator.setAttribute('aria-hidden', 'true')
    button.append(names[column], indicator)
    button.addEventListener('click', event => sort(column, event.altKey))
    header.replaceChildren(button)
  })
  thenBy.addEventListener('change', () => {
    if (thenBy.value !== '') sort(Number(thenBy.value), true)
  })
  controls.querySelector('button').addEventListener('click', () => {
    keys = [initial(scanned)]
    render()
  })
  render()
  controls.hidden = false
})()
