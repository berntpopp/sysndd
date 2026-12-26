import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { mount } from '@vue/test-utils';
import { defineComponent, h } from 'vue';
import { resetFilterSyncInstance, useFilterSync, type FilterSyncReturn } from './useFilterSync';

/** Opens a page that uses the filters, the way the router does: address first. */
function openPage(url: string) {
  window.history.pushState({ current: url }, '', url);
  let sync!: FilterSyncReturn;
  const wrapper = mount(
    defineComponent({
      setup() {
        sync = useFilterSync();
        return () => h('div', sync.filterState.value.search);
      },
    })
  );
  return { wrapper, sync };
}

/** The browser's Back or Forward button. */
function traverseTo(url: string) {
  window.history.replaceState({ current: url }, '', url);
  window.dispatchEvent(new PopStateEvent('popstate'));
}

describe('useFilterSync', () => {
  beforeEach(() => resetFilterSyncInstance());
  afterEach(() => resetFilterSyncInstance());

  it('reads typed filters from the address', () => {
    const { sync } = openPage('/analysis?tab=networks&search=PKD*&fdr=0.05&category=GO&cluster=3');
    expect(sync.filterState.value).toEqual({
      tab: 'networks',
      search: 'PKD*',
      fdr: 0.05,
      category: 'GO',
      cluster: 3,
    });
    expect(sync.activeFilterCount.value).toBe(4);
  });

  it('writes changes to the address, keeps foreign parameters and the router state in step', () => {
    const { sync } = openPage('/analysis?tab=networks&algorithm=leiden#graph');
    sync.setSearch('BRCA?');
    sync.setCluster(2);
    expect(window.location.search).toBe('?tab=networks&algorithm=leiden&search=BRCA%3F&cluster=2');
    expect(window.location.hash).toBe('#graph');
    expect(window.history.state.current).toBe(
      '/analysis?tab=networks&algorithm=leiden&search=BRCA%3F&cluster=2#graph'
    );
    sync.clearAllFilters();
    expect(window.location.search).toBe('?tab=networks&algorithm=leiden');
  });

  it('still follows Back and Forward after the first page that used it is gone', () => {
    openPage('/analysis?search=first').wrapper.unmount();
    const { sync, wrapper } = openPage('/GeneNetworks?search=second');
    traverseTo('/GeneNetworks?search=third');
    expect(sync.filterState.value.search).toBe('third');
    wrapper.unmount();
  });

  it('shows the filters of the page that was opened, not those of the previous one', () => {
    const first = openPage('/analysis?search=first&cluster=4');
    first.wrapper.unmount();
    const second = openPage('/GeneNetworks');
    expect(second.sync.filterState.value.search).toBe('');
    expect(second.sync.filterState.value.cluster).toBeNull();
    second.sync.setFdr(0.01);
    expect(window.location.pathname + window.location.search).toBe('/GeneNetworks?fdr=0.01');
  });
});
