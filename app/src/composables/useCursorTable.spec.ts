import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { defineComponent, h, nextTick, reactive } from 'vue';
import { flushPromises, mount, type VueWrapper } from '@vue/test-utils';
import { createPinia, setActivePinia } from 'pinia';
import { AxiosError, AxiosHeaders } from 'axios';
import { useCursorTable, type CursorTableOptions, type CursorTableQuery } from './useCursorTable';
import {
  cursorForPage,
  type CursorTableFilter,
  type CursorTableInputs,
} from './useCursorTableState';

const makeToast = vi.fn();
const fetchPage = vi.fn<(query: CursorTableQuery) => Promise<unknown>>();
const fetchExport = vi.fn();
let wrapper: VueWrapper | undefined;

const createFilter = (): CursorTableFilter => ({
  any: { content: null, join_char: null, operator: 'contains' },
  symbol: { content: null, join_char: null, operator: 'contains' },
});

/** Page 2 of 4; cursors are gene symbols. */
const pageTwo = {
  data: [{ symbol: 'BRCA1' }],
  meta: [
    {
      totalItems: 40,
      currentPage: 2,
      totalPages: 4,
      prevItemID: 'null',
      currentItemID: 'ABCA5',
      nextItemID: 'CDKL5',
      lastItemID: 'ZNF292',
    },
  ],
};

function mountTable(
  inputs: CursorTableInputs = {},
  options: Partial<CursorTableOptions<CursorTableFilter, { data?: unknown; meta?: unknown }>> = {}
) {
  let table!: ReturnType<typeof useCursorTable<CursorTableFilter, typeof pageTwo>>;
  wrapper = mount(
    defineComponent({
      setup() {
        table = useCursorTable({
          inputs: Object.assign(inputs, {
            sortInput: '+symbol',
            pageSizeInput: 10,
            ...inputs,
          }),
          createFilter,
          defaultSort: { key: 'symbol', order: 'asc' },
          makeToast,
          fetchPage: fetchPage as never,
          debounceMs: 0,
          exportRows: { fetch: fetchExport, filename: () => 'rows.xlsx' },
          ...(options as object),
        });
        return () => h('div');
      },
    })
  );
  return table;
}

const lastQuery = () => fetchPage.mock.calls.at(-1)![0];

function badRequest() {
  const config = { headers: new AxiosHeaders() };
  return new AxiosError('Bad Request', 'ERR_BAD_REQUEST', config, null, {
    status: 400,
    statusText: 'Bad Request',
    headers: {},
    config,
    data: { title: 'Bad Request', detail: 'Unknown cursor' },
  });
}

beforeEach(() => {
  setActivePinia(createPinia());
  window.history.replaceState({ position: 3 }, '', '/Genes');
  makeToast.mockReset();
  fetchExport.mockReset();
  fetchPage.mockReset().mockResolvedValue(pageTwo);
});

afterEach(() => {
  wrapper?.unmount();
  wrapper = undefined;
  vi.useRealTimers();
  vi.unstubAllGlobals();
  vi.restoreAllMocks();
});

describe('cursorForPage', () => {
  const position = {
    currentPage: 3,
    totalPages: 9,
    prevItemID: 10,
    currentItemID: 20,
    nextItemID: 30,
    lastItemID: 80,
  };

  it.each([
    ['first', 1, 0],
    ['previous', 2, 10],
    ['current', 3, 20],
    ['next', 4, 30],
    ['last', 9, 80],
  ])('maps the %s page to its cursor', (_name, page, cursor) => {
    expect(cursorForPage(page, position)).toBe(cursor);
  });
});

describe('useCursorTable: opening a table', () => {
  it('sends the state of the link in the single first request', async () => {
    const table = mountTable({
      sortInput: '-symbol',
      filterInput: 'contains(symbol,ARID)',
      pageAfterInput: 'ABCA5',
      pageSizeInput: 25,
    });
    await flushPromises();

    expect(fetchPage).toHaveBeenCalledTimes(1);
    expect(lastQuery()).toEqual({
      sort: '-symbol',
      filter: 'contains(symbol,ARID)',
      pageAfter: 'ABCA5',
      pageSize: 25,
    });
    expect(table.filter.value.symbol.content).toBe('ARID');
    expect(table.sortBy.value).toEqual([{ key: 'symbol', order: 'desc' }]);
  });

  it('reads a sort whose "+" arrived as a space', async () => {
    mountTable({ sortInput: ' symbol' });
    await flushPromises();
    expect(lastQuery().sort).toBe('+symbol');
  });

  it('applies rows, paging and columns of the response', async () => {
    const onMeta = vi.fn();
    const table = mountTable({}, { onMeta });
    await flushPromises();

    expect(table.items.value).toEqual(pageTwo.data);
    expect(table.totalRows.value).toBe(40);
    expect(table.currentPage.value).toBe(2);
    expect(table.prevItemID.value).toBe(0);
    expect(table.isBusy.value).toBe(false);
    expect(table.loading.value).toBe(false);
    expect(onMeta).toHaveBeenCalledWith(pageTwo.meta[0]);
  });
});

describe('useCursorTable: filter changes', () => {
  it.each([
    [
      'typing into a bound field',
      (t: ReturnType<typeof mountTable>) => {
        t.filter.value.any.content = 'kinase';
      },
      'contains(any,kinase)',
    ],
    [
      'a handler that calls filtered()',
      (t: ReturnType<typeof mountTable>) => {
        t.filter.value.any.content = 'kinase';
        t.filtered();
      },
      'contains(any,kinase)',
    ],
    [
      'setFilterField',
      (t: ReturnType<typeof mountTable>) => t.setFilterField('symbol', 'A'),
      'contains(symbol,A)',
    ],
  ])('starts at the first page after %s', async (_name, change, filter) => {
    const table = mountTable({ pageAfterInput: 'ABCA5' });
    await flushPromises();
    fetchPage.mockClear();

    change(table);
    await flushPromises();

    expect(fetchPage).toHaveBeenCalledTimes(1);
    expect(lastQuery()).toMatchObject({ filter, pageAfter: 0 });
  });

  it('starts at the first page when the filters are removed', async () => {
    const table = mountTable({ filterInput: 'contains(symbol,A)', pageAfterInput: 'ABCA5' });
    await flushPromises();
    fetchPage.mockClear();

    table.removeFilters();
    await flushPromises();

    expect(fetchPage).toHaveBeenCalledTimes(1);
    expect(lastQuery()).toMatchObject({ filter: '', pageAfter: 0 });
  });

  it('can remove a linked filter that the form does not show', async () => {
    const table = mountTable({ filterInput: 'or(equals(symbol,A),equals(symbol,B))' });
    await flushPromises();
    expect(lastQuery().filter).toBe('or(equals(symbol,A),equals(symbol,B))');

    table.removeFilters();
    await flushPromises();
    expect(lastQuery().filter).toBe('');
  });

  it('does not reload when a search box without text is cleared', async () => {
    const table = mountTable();
    await flushPromises();
    fetchPage.mockClear();
    table.removeSearch();
    await flushPromises();
    expect(fetchPage).not.toHaveBeenCalled();
  });
});

describe('useCursorTable: paging and sorting', () => {
  it('keeps the filter text of the link while paging', async () => {
    // Same filter, spelled with spaces: paging must not count as a filter change.
    const filterInput = 'contains( symbol,ARID)';
    const table = mountTable({ filterInput });
    await flushPromises();

    table.handlePageChange(3);
    await flushPromises();

    expect(lastQuery()).toMatchObject({ filter: filterInput, pageAfter: 'CDKL5' });
  });

  it('starts at the first page for a new page size and a new sort', async () => {
    const table = mountTable({ pageAfterInput: 'ABCA5' });
    await flushPromises();

    table.handlePerPageChange('50');
    await flushPromises();
    expect(lastQuery()).toMatchObject({ pageSize: 50, pageAfter: 0 });

    table.handleSortUpdate({ sortBy: 'entity_id', sortDesc: true });
    await flushPromises();
    expect(lastQuery()).toMatchObject({ sort: '-entity_id', pageAfter: 0 });

    table.handleSortByUpdate([]);
    await flushPromises();
    expect(lastQuery().sort).toBe('+symbol');
  });

  it('does not reload when the header repeats the current sort', async () => {
    const table = mountTable({ sortInput: 'symbol' });
    await flushPromises();
    fetchPage.mockClear();
    table.handleSortByUpdate([{ key: 'symbol', order: 'asc' }]);
    await flushPromises();
    expect(fetchPage).not.toHaveBeenCalled();
  });
});

describe('useCursorTable: requests', () => {
  it('drops a response that a newer request has replaced', async () => {
    const table = mountTable();
    await flushPromises();
    const resolvers: Array<(value: unknown) => void> = [];
    fetchPage.mockImplementation(() => new Promise((resolve) => resolvers.push(resolve)));

    table.setFilterField('symbol', 'OLD');
    table.setFilterField('symbol', 'NEW');
    resolvers[1]({ ...pageTwo, data: [{ symbol: 'NEW' }] });
    await flushPromises();
    resolvers[0]({ ...pageTwo, data: [{ symbol: 'OLD' }] });
    await flushPromises();

    expect(table.items.value).toEqual([{ symbol: 'NEW' }]);
  });

  it('merges several triggers within the debounce', async () => {
    vi.useFakeTimers();
    const table = mountTable({}, { debounceMs: 50 });
    await nextTick();
    await vi.advanceTimersByTimeAsync(60);
    fetchPage.mockClear();

    table.setFilterField('symbol', 'A');
    table.setFilterField('symbol', 'AB');
    await vi.advanceTimersByTimeAsync(60);

    expect(fetchPage).toHaveBeenCalledTimes(1);
    expect(lastQuery().filter).toBe('contains(symbol,AB)');
  });

  it('returns to the first page once when the API no longer knows the cursor', async () => {
    fetchPage.mockRejectedValueOnce(badRequest());
    const table = mountTable({ pageAfterInput: 'GONE' });
    await flushPromises();

    expect(fetchPage).toHaveBeenCalledTimes(2);
    expect(lastQuery().pageAfter).toBe(0);
    expect(makeToast).not.toHaveBeenCalled();
    expect(table.items.value).toEqual(pageTwo.data);
    expect(table.isBusy.value).toBe(false);
  });

  it('reports an invalid filter instead of retrying for ever', async () => {
    const error = badRequest();
    fetchPage.mockRejectedValue(error);
    const table = mountTable({ pageAfterInput: 'GONE', filterInput: 'nonsense' });
    await flushPromises();

    expect(fetchPage).toHaveBeenCalledTimes(2);
    expect(makeToast).toHaveBeenCalledTimes(1);
    expect(makeToast).toHaveBeenCalledWith(error, 'Error', 'danger');
    expect(table.isBusy.value).toBe(false);
  });

  it('empties the table without a request when there is nothing to ask for', async () => {
    let selected = true;
    const table = mountTable({}, { canLoad: () => selected });
    await flushPromises();
    fetchPage.mockClear();

    selected = false;
    table.filtered();

    expect(fetchPage).not.toHaveBeenCalled();
    expect(table.items.value).toEqual([]);
    expect(table.totalRows.value).toBe(0);
    expect(table.isBusy.value).toBe(false);
  });

  it('does nothing after it was unmounted', async () => {
    const table = mountTable();
    wrapper!.unmount();
    await flushPromises();
    table.filtered();
    await flushPromises();
    expect(fetchPage).not.toHaveBeenCalled();
  });
});

describe('useCursorTable: address bar and links', () => {
  it('writes the state after a successful load, not for the first one', async () => {
    const table = mountTable();
    await flushPromises();
    expect(window.location.search).toBe('');

    table.setFilterField('symbol', 'A&B');
    await flushPromises();

    const query = new URLSearchParams(window.location.search);
    expect(query.get('filter')).toBe('contains(symbol,A&B)');
    expect(query.get('page_after')).toBe('ABCA5');
    // vue-router restores the entry from this field when the user goes back.
    expect(window.history.state).toEqual({
      position: 3,
      current: window.location.pathname + window.location.search,
    });
  });

  it('leaves the address bar alone for embedded tables', async () => {
    const table = mountTable({}, { syncUrl: () => false });
    await flushPromises();
    table.setFilterField('symbol', 'A');
    await flushPromises();
    expect(window.location.search).toBe('');
  });

  it('copies a link that restores the same request', async () => {
    const writeText = vi.fn().mockResolvedValue(undefined);
    vi.stubGlobal('navigator', { clipboard: { writeText } });
    const table = mountTable();
    await flushPromises();
    table.setFilterField('any', 'x & y (z), 5%');
    await flushPromises();
    const shown = lastQuery();

    await table.copyLinkToClipboard();

    const query = new URL(writeText.mock.calls[0][0], 'https://example.org').searchParams;
    expect(query.get('sort')).toBe(shown.sort);
    expect(query.get('filter')).toBe(shown.filter);
    expect(makeToast).toHaveBeenCalledWith('Link copied to clipboard', 'Info', 'info');
  });

  it('says so when the link could not be copied', async () => {
    vi.stubGlobal('navigator', {
      clipboard: { writeText: vi.fn().mockRejectedValue(new Error('denied')) },
    });
    const table = mountTable();
    await table.copyLinkToClipboard();
    expect(makeToast).toHaveBeenCalledWith(expect.any(String), 'Copy link', 'warning');
  });
});

describe('useCursorTable: another query for the open page', () => {
  it('replaces the whole state with one request', async () => {
    const inputs = reactive<CursorTableInputs>({
      filterInput: 'contains(symbol,A)',
      pageAfterInput: 'ABCA5',
    });
    const table = mountTable(inputs);
    await flushPromises();
    fetchPage.mockClear();

    Object.assign(inputs, {
      sortInput: '-symbol',
      filterInput: 'contains(any,x)',
      pageAfterInput: undefined,
      pageSizeInput: 25,
    });
    await flushPromises();

    expect(fetchPage).toHaveBeenCalledOnce();
    expect(lastQuery()).toMatchObject({
      sort: '-symbol',
      filter: 'contains(any,x)',
      pageAfter: 0,
      pageSize: 25,
    });
    expect(table.filter.value.symbol.content).toBeNull();
  });

  it('goes back to the defaults when the query is empty', async () => {
    const inputs = reactive<CursorTableInputs>({ filterInput: 'contains(symbol,A)' });
    mountTable(inputs);
    await flushPromises();

    Object.assign(inputs, { sortInput: undefined, filterInput: undefined });
    await flushPromises();

    expect(lastQuery()).toMatchObject({ sort: '+symbol', filter: '', pageAfter: 0 });
  });
});

describe('useCursorTable: Excel export', () => {
  it.each([
    [10_000, false],
    [10_001, true],
  ])('of %i matching rows warns about missing rows: %s', async (totalItems, warns) => {
    fetchPage.mockResolvedValue({ data: [], meta: [{ ...pageTwo.meta[0], totalItems }] });
    fetchExport.mockResolvedValue(new Blob(['x']));
    vi.spyOn(window.URL, 'createObjectURL').mockReturnValue('blob:rows');
    vi.spyOn(window.URL, 'revokeObjectURL').mockReturnValue(undefined);
    vi.spyOn(HTMLAnchorElement.prototype, 'click').mockReturnValue(undefined);
    const table = mountTable();
    await flushPromises();

    await table.requestExcel();

    expect(makeToast).toHaveBeenCalledTimes(warns ? 1 : 0);
    if (warns) {
      expect(makeToast).toHaveBeenCalledWith(
        expect.stringContaining('first 10,000 of 10,001'),
        'Export incomplete',
        'warning'
      );
    }
  });

  it('exports with the current sort and filter and releases the file', async () => {
    const blob = new Blob(['x']);
    fetchExport.mockResolvedValue(blob);
    vi.spyOn(window.URL, 'createObjectURL').mockReturnValue('blob:rows');
    const revoke = vi.spyOn(window.URL, 'revokeObjectURL').mockReturnValue(undefined);
    vi.spyOn(HTMLAnchorElement.prototype, 'click').mockReturnValue(undefined);
    const table = mountTable({ filterInput: 'contains(symbol,A)' });

    await table.requestExcel();

    expect(fetchExport).toHaveBeenCalledWith({ sort: '+symbol', filter: 'contains(symbol,A)' });
    expect(revoke).toHaveBeenCalledWith('blob:rows');
    expect(table.downloading.value).toBe(false);
  });

  it('reports a failed export', async () => {
    const error = new Error('boom');
    fetchExport.mockRejectedValue(error);
    const table = mountTable();
    await table.requestExcel();
    expect(makeToast).toHaveBeenCalledWith(error, 'Error', 'danger');
    expect(table.downloading.value).toBe(false);
  });
});
