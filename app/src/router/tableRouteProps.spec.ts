import { describe, expect, it } from 'vitest';
import { createMemoryHistory, createRouter } from 'vue-router';
import { buildTableShareUrl } from '@/utils/tableUrl';
import { tableRouteProps } from './tableRouteProps';

const router = createRouter({
  history: createMemoryHistory(),
  routes: [{ path: '/Table', component: { template: '<div />' } }],
});

describe('tableRouteProps', () => {
  it('restores the table state from a copied link', () => {
    const link = buildTableShareUrl(
      { sort: '+symbol', filter: 'contains(any,a & b)', pageAfter: 'PMID:123', pageSize: 25 },
      '/Table'
    );
    expect(tableRouteProps(router.resolve(link.slice(link.indexOf('/Table'))))).toEqual({
      sortInput: '+symbol',
      filterInput: 'contains(any,a & b)',
      pageAfterInput: 'PMID:123',
      pageSizeInput: 25,
    });
  });

  it('leaves absent and empty parameters to the defaults of the component', () => {
    expect(tableRouteProps(router.resolve('/Table?filter=&page_size=x'))).toEqual({
      sortInput: undefined,
      filterInput: undefined,
      pageAfterInput: undefined,
      pageSizeInput: undefined,
    });
  });

  it.each(['0', '-5', '2.5', '1e9', 'all'])('ignores the unusable page size %s', (value) => {
    const { pageSizeInput } = tableRouteProps(router.resolve(`/Table?page_size=${value}`));
    expect(pageSizeInput).toBeUndefined();
  });

  it('takes the first of a repeated parameter', () => {
    expect(tableRouteProps(router.resolve('/Table?sort=a&sort=b')).sortInput).toBe('a');
  });
});
