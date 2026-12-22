// A cursor points into the result list it came from. Whatever table the user is
// in, a new filter must therefore ask for the first page: with the old cursor the
// API skips the matching rows before it, and the table looks empty. The address bar
// follows, so that the Back button returns to the same rows.
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { defineComponent, h, type Ref } from 'vue';
import { flushPromises, mount, type VueWrapper } from '@vue/test-utils';
import { createPinia, setActivePinia } from 'pinia';

const list = vi.hoisted(() => vi.fn());

vi.mock('@/api/entity', async (original) => ({
  ...(await original<object>()),
  listEntities: list,
}));
vi.mock('@/api/genes', async (original) => ({ ...(await original<object>()), listGenes: list }));
vi.mock('@/api/phenotype', async (original) => ({
  ...(await original<object>()),
  browsePhenotypeEntities: list,
}));
vi.mock('@/api/list', async (original) => ({
  ...(await original<object>()),
  listPhenotypes: vi.fn().mockResolvedValue({ data: [] }),
}));
vi.mock('@/api/logging', async (original) => ({ ...(await original<object>()), listLogs: list }));
vi.mock('@/api/user', async (original) => ({
  ...(await original<object>()),
  getUserTable: list,
  listUsersByRole: vi.fn().mockResolvedValue([]),
}));
vi.mock('@/api/publication', async (original) => ({
  ...(await original<object>()),
  listPublications: list,
  listPubtatorTable: list,
  listPubtatorGenes: list,
}));
vi.mock('@/api/comparisons', async (original) => ({
  ...(await original<object>()),
  browseComparisons: list,
}));
vi.mock('@/api/ontology', async (original) => ({
  ...(await original<object>()),
  listVariantOntology: list,
}));
vi.mock('bootstrap-vue-next', async (original) => ({
  ...(await original<object>()),
  useToast: () => ({ create: vi.fn() }),
}));
vi.mock('vue-router', async (original) => ({
  ...(await original<object>()),
  useRoute: () => ({ path: '/table', query: {} }),
}));

import { useEntitiesTable } from './useEntitiesTable';
import { useGenesTable } from './useGenesTable';
import { useLogTable } from './useLogTable';
import { usePhenotypeEntitiesTable } from './usePhenotypeEntitiesTable';
import { usePublicationsTable } from '@/components/analyses/usePublicationsTable';
import { usePubtatorPublicationTable } from '@/components/analyses/usePubtatorPublicationTable';
import { usePubtatorGenesTable } from '@/components/analyses/usePubtatorGenesTable';
import { useCurationComparisonsTable } from '@/components/analyses/useCurationComparisonsTable';
import { useOntologyAdminTable } from '@/views/admin/composables/useOntologyAdminTable';
import { useUserData } from '@/views/admin/composables/useUserData';

interface CursorTable {
  filter: Ref<Record<string, { content: unknown }>>;
  handlePageChange: (page: number) => void;
  setInitialized?: () => void;
  loadData: () => void;
}

const props = { pageSizeInput: 10, sortInput: '+x', fspecInput: '' };
const tables: Array<[string, () => unknown]> = [
  ['entities', () => useEntitiesTable({ ...props, showFilterControls: true } as never)],
  ['genes', () => useGenesTable(props)],
  ['phenotype entities', () => usePhenotypeEntitiesTable(props)],
  ['logs', () => useLogTable(props)],
  ['publications', () => usePublicationsTable(props)],
  ['PubTator publications', () => usePubtatorPublicationTable(props)],
  ['PubTator genes', () => usePubtatorGenesTable(props as never, vi.fn())],
  ['curation comparisons', () => useCurationComparisonsTable(props)],
  ['variation ontology', () => useOntologyAdminTable()],
  ['users', () => useUserData()],
];

let wrapper: VueWrapper | undefined;
const lastQuery = () => list.mock.calls.at(-1)![0];
// The tables debounce their requests, some of them in two steps.
const untilQuery = async (expected: Record<string, unknown>) => {
  await vi.waitFor(() => expect(list).toHaveBeenLastCalledWith(expect.objectContaining(expected)), {
    timeout: 4000,
  });
  await flushPromises();
};

beforeEach(() => {
  setActivePinia(createPinia());
  window.history.replaceState(null, '', '/table');
  list.mockReset().mockImplementation(({ page_after }: { page_after: string | number }) => {
    const second = String(page_after) === 'cursor-2';
    return Promise.resolve({
      data: [],
      meta: [
        {
          totalItems: 40,
          currentPage: second ? 2 : 1,
          totalPages: 4,
          prevItemID: 'null',
          currentItemID: second ? 'cursor-2' : 0,
          nextItemID: 'cursor-2',
          lastItemID: 'cursor-4',
        },
      ],
    });
  });
});

afterEach(() => {
  wrapper?.unmount();
  wrapper = undefined;
});

describe('cursor tables', () => {
  it.each(tables)('%s: go to page 2, then filter from the first page', async (_name, create) => {
    let table!: CursorTable;
    wrapper = mount(
      defineComponent({
        setup() {
          table = create() as CursorTable;
          return () => h('div');
        },
      })
    );
    if (table.setInitialized) {
      table.loadData();
      table.setInitialized();
    }
    await untilQuery({});

    table.handlePageChange(2);
    await untilQuery({ page_after: 'cursor-2' });

    table.filter.value.any.content = 'kinase';
    await untilQuery({ filter: expect.stringContaining('contains(any,kinase)') });
    expect(String(lastQuery().page_after)).toBe('0');
    await vi.waitFor(() =>
      expect(new URLSearchParams(window.location.search).get('filter')).toContain('kinase')
    );
  });
});
