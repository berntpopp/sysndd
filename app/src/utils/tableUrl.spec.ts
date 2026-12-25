import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { createRouter, createWebHistory } from 'vue-router';
import {
  buildTableQuery,
  buildTableShareUrl,
  copyTextToClipboard,
  normalizeCursor,
  replaceBrowserUrl,
} from './tableUrl';

describe('normalizeCursor', () => {
  it.each([null, undefined, '', '0', 0, 'null', NaN, {}])(
    'treats %s as the first page',
    (value) => {
      expect(normalizeCursor(value)).toBe(0);
    }
  );

  it('keeps numeric and text cursors as they are', () => {
    expect(normalizeCursor(42)).toBe(42);
    expect(normalizeCursor('PMID:123')).toBe('PMID:123');
  });
});

describe('buildTableQuery', () => {
  it('survives a round trip through the URL with any search text', () => {
    const filter = 'contains(any,A&B = 50% + "x" #1)';
    const query = new URLSearchParams(
      buildTableQuery({ sort: '+symbol', filter, pageAfter: 'ABCA5', pageSize: 25 })
    );

    expect(Object.fromEntries(query)).toEqual({
      sort: '+symbol',
      filter,
      page_after: 'ABCA5',
      page_size: '25',
    });
  });

  it('leaves out an empty filter and the first-page cursor', () => {
    expect(buildTableQuery({ sort: '-id', filter: '', pageAfter: '0', pageSize: 10 })).toBe(
      'sort=-id&page_size=10'
    );
  });

  it('builds an absolute link', () => {
    expect(
      buildTableShareUrl({ sort: '-id', filter: '', pageAfter: 0, pageSize: 10 }, '/Genes')
    ).toBe(`${window.location.origin}/Genes?sort=-id&page_size=10`);
  });
});

describe('replaceBrowserUrl', () => {
  const startUrl = window.location.href;

  beforeEach(() => window.history.replaceState(null, '', '/'));
  afterEach(() => window.history.replaceState(null, '', startUrl));

  it('lets the Back button return to the filtered table', async () => {
    const component = { template: '<div />' };
    const router = createRouter({
      history: createWebHistory(),
      routes: [
        { path: '/', component },
        { path: '/Genes', component },
        { path: '/Genes/:id', component },
      ],
    });
    await router.push('/Genes');

    replaceBrowserUrl('/Genes?filter=contains(symbol,ARID)');
    // vue-router rewrites the current entry from `history.state.current` before it
    // adds the next one; a stale value there loses the filter.
    const written: string[] = [];
    const replaceState = vi
      .spyOn(window.history, 'replaceState')
      .mockImplementation((_state, _title, url) => void written.push(String(url)));
    await router.push('/Genes/HGNC:1');
    replaceState.mockRestore();

    expect(written[0]).toContain('/Genes?filter=contains(symbol,ARID)');
  });

  it('keeps the other fields of the history state', () => {
    window.history.replaceState({ position: 7, back: '/x' }, '', '/Genes');
    replaceBrowserUrl('/Genes?page_size=10');
    expect(window.history.state).toEqual({
      position: 7,
      back: '/x',
      current: '/Genes?page_size=10',
    });
    expect(window.location.search).toBe('?page_size=10');
  });
});

describe('copyTextToClipboard', () => {
  afterEach(() => vi.unstubAllGlobals());

  it('reports whether the text was copied', async () => {
    const writeText = vi.fn().mockResolvedValue(undefined);
    vi.stubGlobal('navigator', { clipboard: { writeText } });
    await expect(copyTextToClipboard('x')).resolves.toBe(true);
    expect(writeText).toHaveBeenCalledWith('x');
  });

  it('does not throw when the browser refuses or has no clipboard', async () => {
    vi.stubGlobal('navigator', {
      clipboard: { writeText: vi.fn().mockRejectedValue(new Error('denied')) },
    });
    await expect(copyTextToClipboard('x')).resolves.toBe(false);
    vi.stubGlobal('navigator', {});
    await expect(copyTextToClipboard('x')).resolves.toBe(false);
  });
});
