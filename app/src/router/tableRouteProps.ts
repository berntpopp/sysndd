// router/tableRouteProps.ts
import type { LocationQueryValue, RouteLocationNormalized } from 'vue-router';

const first = (value: LocationQueryValue | LocationQueryValue[] | undefined) =>
  (Array.isArray(value) ? value[0] : value) || undefined;

/** The API refuses a page size that is not a positive whole number. */
const pageSize = (value: string | undefined): number | undefined =>
  value && /^[1-9]\d*$/.test(value) ? Number(value) : undefined;

/**
 * Route props for a component that takes its table state from the query string,
 * in the form "copy link" writes it (see utils/tableUrl.ts). Absent parameters
 * stay undefined, so the component's own defaults apply.
 */
export function tableRouteProps({ query }: Pick<RouteLocationNormalized, 'query'>) {
  return {
    sortInput: first(query.sort),
    filterInput: first(query.filter),
    pageAfterInput: first(query.page_after),
    pageSizeInput: pageSize(first(query.page_size)),
  };
}
