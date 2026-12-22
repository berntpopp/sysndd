import { beforeAll, describe, expect, it, vi } from 'vitest';
import { ref } from 'vue';

vi.mock('cytoscape', async (importOriginal) => {
  const actual = await importOriginal<{ default: typeof import('cytoscape') }>();
  const headless = (options: object) =>
    actual.default({ ...options, container: undefined, headless: true, styleEnabled: true });
  return { default: Object.assign(headless, { use: actual.default.use }) };
});

import { usePhenotypeCytoscape } from './usePhenotypeCytoscape';

describe('usePhenotypeCytoscape', () => {
  beforeAll(() => {
    vi.spyOn(console, 'warn').mockImplementation(() => {});
  });

  it('draws one node per cluster and no relationships between them', () => {
    const graph = usePhenotypeCytoscape({ container: ref(document.createElement('div')) });
    graph.initializeCytoscape();
    graph.updateElements([
      { cluster: 1, cluster_size: 10 },
      { cluster: 2, cluster_size: 30 },
      { cluster: 3, cluster_size: 20 },
    ]);

    const cy = graph.cy()!;
    expect(cy.nodes().map((node) => node.data('clusterId'))).toEqual([1, 2, 3]);
    expect(cy.edges()).toHaveLength(0);
    graph.destroy();
  });
});
