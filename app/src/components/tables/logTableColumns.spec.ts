// The logs endpoint refuses filters and sorts on columns it does not know, so
// everything the log table offers must be on the endpoint's own lists.
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { describe, expect, it } from 'vitest';
import { mount } from '@vue/test-utils';
import LogFilterToolbar from './LogFilterToolbar.vue';
import { LOG_MOBILE_SORT_OPTIONS, LOG_TABLE_FIELDS } from './logTableConfig';
import { createEmptyLogFilter } from './useLogTable';

const source = readFileSync(
  resolve(process.cwd(), '../api/functions/logging-query-builders.R'),
  'utf8'
);
function apiColumns(name: string): string[] {
  const list = new RegExp(`^${name} <- c\\(([^)]*)\\)`, 'm').exec(source)?.[1] ?? '';
  return [...list.matchAll(/"(\w+)"/g)].map((match) => match[1]);
}

describe('columns of the log table', () => {
  const filterable = apiColumns('LOGGING_ALLOWED_COLUMNS');
  const sortable = apiColumns('LOGGING_ALLOWED_SORT_COLUMNS');

  it('filters only by columns of the API', () => {
    expect(filterable).toContain('request_method');
    // "any" searches several columns at once.
    expect(['any', ...filterable]).toEqual(
      expect.arrayContaining(Object.keys(createEmptyLogFilter()))
    );
  });

  it('offers no mobile filter for a field the filter does not have', async () => {
    const filter = createEmptyLogFilter();
    const wrapper = mount(LogFilterToolbar, {
      shallow: true,
      props: {
        filter,
        totalRows: 0,
        perPage: 10,
        currentPage: 1,
        pageOptions: [10],
        showPaginationControls: false,
        methodOptions: [],
        statusOptions: [],
        mobileSortOptions: [],
        mobileSortValue: '-id',
        hasActiveFilters: false,
        activeFilters: [],
      } as never,
    });
    const { mobileFilterFields } = wrapper.vm as unknown as {
      mobileFilterFields: Array<{ key: string }>;
    };
    expect(Object.keys(filter)).toEqual(
      expect.arrayContaining(mobileFilterFields.map(({ key }) => key))
    );
  });

  it('sorts only by columns the API can sort', () => {
    const offered = [
      ...LOG_TABLE_FIELDS.filter((field) => field.sortable).map((field) => field.key),
      ...LOG_MOBILE_SORT_OPTIONS.map((option) => option.value.slice(1)),
    ];
    expect(sortable).toEqual(expect.arrayContaining(offered));
  });
});
