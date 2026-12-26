import { describe, expect, it } from 'vitest';
import type { RouteLocationNormalizedLoaded } from 'vue-router';
import { useJobHistoryUrlState } from './useJobHistoryUrlState';

describe('useJobHistoryUrlState', () => {
  it('keeps the router state of the history entry when it rewrites the address', () => {
    window.history.replaceState(
      { back: '/', current: '/ManageAnnotations', position: 3 },
      '',
      '/ManageAnnotations#jobs'
    );
    const state = useJobHistoryUrlState({ query: {} } as RouteLocationNormalizedLoaded);

    state.handleSearchChange('hgnc & omim');

    expect(window.location.search).toBe('?search=hgnc+%26+omim');
    expect(window.history.state).toEqual({
      back: '/',
      current: '/ManageAnnotations?search=hgnc+%26+omim#jobs',
      position: 3,
    });
  });
});
