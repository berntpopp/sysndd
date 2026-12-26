import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { flushPromises, mount } from '@vue/test-utils';
import { beforeEach, describe, expect, it, vi } from 'vitest';

const { searchEntities } = vi.hoisted(() => ({ searchEntities: vi.fn() }));
vi.mock('@/api/search', () => ({ searchEntities }));
vi.mock('@unhead/vue', () => ({ useHead: vi.fn() }));
vi.mock('@/composables/useToast', () => ({ default: () => ({ makeToast: vi.fn() }) }));

import SearchView from './SearchView.vue';

const source = readFileSync(resolve(process.cwd(), 'src/views/pages/SearchView.vue'), 'utf8');

describe('SearchView visual contract', () => {
  it('does not animate relevance width', () => {
    expect(source).not.toMatch(/transition\s*:\s*width\b/);
  });
});

describe('SearchView requests', () => {
  const push = vi.fn().mockResolvedValue(undefined);
  const open = () =>
    mount(SearchView, {
      shallow: true,
      global: {
        mocks: { $route: { params: { search_term: 'ARID1B' } }, $router: { push } },
      },
    });

  beforeEach(() => {
    push.mockClear();
    searchEntities.mockReset();
  });

  it('searches once per visit and opens a single result', async () => {
    searchEntities.mockResolvedValue([{ results: 'ARID1B', link: '/Genes/HGNC:18040' }]);
    open();
    await flushPromises();
    expect(searchEntities).toHaveBeenCalledExactlyOnceWith('ARID1B', { helper: false });
    expect(push).toHaveBeenCalledExactlyOnceWith('/Genes/HGNC:18040');
  });

  it('does not redirect a user who already left the page', async () => {
    let answer!: (rows: unknown[]) => void;
    searchEntities.mockReturnValue(new Promise((resolve) => (answer = resolve)));
    open().unmount();
    answer([{ results: 'ARID1B', link: '/Genes/HGNC:18040' }]);
    await flushPromises();
    expect(push).not.toHaveBeenCalled();
  });
});
