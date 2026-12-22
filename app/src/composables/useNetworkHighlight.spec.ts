import { describe, expect, it } from 'vitest';
import cytoscape from 'cytoscape';
import { useNetworkHighlight } from './useNetworkHighlight';

function network() {
  return cytoscape({
    headless: true,
    styleEnabled: true,
    layout: { name: 'preset' },
    elements: [
      { data: { id: 'cluster-1', isClusterParent: true } },
      ...['A', 'B', 'C', 'D'].map((id) => ({ data: { id } })),
      { data: { id: 'AB', source: 'A', target: 'B' } },
      { data: { id: 'BC', source: 'B', target: 'C' } },
    ],
  });
}

const withClass = (cy: ReturnType<typeof network>, name: string) =>
  cy
    .elements(`.${name}`)
    .map((element) => element.id())
    .sort();

describe('useNetworkHighlight', () => {
  it('marks a hovered gene with its direct neighbours and dims the rest', () => {
    const cy = network();
    const { highlightState, setupNetworkListeners, isRowHighlighted } = useNetworkHighlight(
      () => cy
    );
    setupNetworkListeners();

    cy.getElementById('A').emit('mouseover');
    expect(withClass(cy, 'hover-highlight')).toEqual(['A']);
    expect(withClass(cy, 'neighbor-highlight')).toEqual(['AB', 'B']);
    expect(withClass(cy, 'dimmed')).toEqual(['BC', 'C', 'D', 'cluster-1']);
    expect(isRowHighlighted('A')).toBe(true);

    cy.getElementById('A').emit('mouseout');
    expect(withClass(cy, 'dimmed')).toEqual([]);
    expect(withClass(cy, 'neighbor-highlight')).toEqual([]);
    expect(highlightState.value.hoveredNodeId).toBeNull();
    cy.destroy();
  });

  it('highlights the gene of a hovered table row and moves with the row', () => {
    const cy = network();
    const { highlightNodeFromTable } = useNetworkHighlight(() => cy);
    highlightNodeFromTable('A');
    highlightNodeFromTable('D');
    expect(withClass(cy, 'table-hover-highlight')).toEqual(['D']);
    expect(withClass(cy, 'neighbor-highlight')).toEqual([]);
    highlightNodeFromTable(null);
    expect(withClass(cy, 'dimmed')).toEqual([]);
    cy.destroy();
  });
});
