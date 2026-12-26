import { mount } from '@vue/test-utils';
import { BPagination } from 'bootstrap-vue-next';
import { describe, expect, it } from 'vitest';
import TablePaginationControls from './TablePaginationControls.vue';

const stubs = {
  BInputGroup: { template: '<div><slot /></div>' },
  BFormSelect: {
    props: ['modelValue', 'options'],
    template:
      '<select v-bind="$attrs" @change="$emit(\'update:modelValue\', Number($event.target.value))"><option v-for="option in options" :key="option" :value="option">{{ option }}</option></select>',
    emits: ['update:modelValue'],
  },
  BPagination: {
    props: ['modelValue', 'limit'],
    template:
      '<nav v-bind="$attrs" :data-limit="limit" @click="$emit(\'update:modelValue\', 2)"><button>Next</button></nav>',
    emits: ['update:modelValue'],
  },
};

describe('TablePaginationControls', () => {
  it('uses the supplied descriptive labels for page size and pagination', () => {
    const wrapper = mount(TablePaginationControls, {
      props: {
        totalRows: 30,
        label: 'Manage users pagination',
        perPageLabel: 'Users per page',
      },
      global: { stubs },
    });

    expect(wrapper.get('[role="group"]').attributes('aria-label')).toBe('Manage users pagination');
    expect(wrapper.get('select').attributes('aria-label')).toBe('Users per page');
    expect(wrapper.get('nav').attributes('aria-label')).toBe('Manage users pagination');
  });

  it('preserves numeric per-page and page-change payloads', async () => {
    const wrapper = mount(TablePaginationControls, {
      props: { totalRows: 30 },
      global: { stubs },
    });

    await wrapper.get('select').setValue('25');
    await wrapper.get('button').trigger('click');

    expect(wrapper.emitted('per-page-change')).toEqual([[25]]);
    expect(wrapper.emitted('page-change')).toEqual([[2]]);
  });

  it('keeps the active page visible on phones and states the page count', () => {
    const wrapper = mount(TablePaginationControls, {
      props: { totalRows: 5150, currentPage: 3 },
      global: { stubs },
    });

    // limit 2 let bootstrap-vue-next hide the active page below sm (PUB-03 / ADM-10)
    expect(Number(wrapper.get('nav').attributes('data-limit'))).toBeGreaterThanOrEqual(3);
    expect(wrapper.text()).toContain('Page 3 of 515');
  });

  it('omits the pager buttons and count when everything fits on one page', () => {
    const wrapper = mount(TablePaginationControls, {
      props: { totalRows: 4 },
      global: { stubs },
    });
    expect(wrapper.text()).not.toContain('Page 1 of');
    // no "« ‹ › »" row of disabled buttons for a single page; its height stays reserved
    expect(wrapper.find('.table-pager--single nav').exists()).toBe(true);
  });

  it('follows a page size the parent learns after mounting', async () => {
    const wrapper = mount(TablePaginationControls, {
      props: { totalRows: 100, initialPerPage: 25 },
      global: { stubs },
    });
    await wrapper.setProps({ initialPerPage: 50 });
    expect(wrapper.text()).toContain('Page 1 of 2');
  });
});

describe('TablePaginationControls with cursor paging', () => {
  // The real BPagination: what counts is which pages a user can reach.
  const mountPager = (currentPage: number) =>
    mount(TablePaginationControls, {
      props: { totalRows: 5150, currentPage, cursorPaging: true, label: 'Genes pagination' },
      global: { components: { BPagination }, stubs: { BInputGroup: true, BFormSelect: true } },
    });
  const buttons = (wrapper: ReturnType<typeof mountPager>) =>
    wrapper.findAll('button').map((button) => button.attributes('aria-label'));

  it('offers the first, previous, next and last page and no other page', () => {
    expect(buttons(mountPager(3))).toEqual([
      'Go to first page',
      'Go to previous page',
      'Go to page 3',
      'Go to next page',
      'Go to last page',
    ]);
    expect(mountPager(3).get('.active').text()).toBe('3');
  });

  it('emits only pages the cursor API can load', async () => {
    const wrapper = mountPager(3);
    for (const button of wrapper.findAll('button')) await button.trigger('click');
    expect(wrapper.emitted('page-change')).toEqual([[1], [2], [4], [515]]);
  });

  it('names the page on screen until the next one has loaded', async () => {
    const wrapper = mountPager(3);
    await wrapper.get('[aria-label="Go to next page"]').trigger('click');
    expect(wrapper.text()).toContain('Page 3 of 515');
    await wrapper.setProps({ currentPage: 4 });
    expect(wrapper.text()).toContain('Page 4 of 515');
  });

  it('disables the moves that lead nowhere', () => {
    expect(buttons(mountPager(1))).toEqual([
      'Go to page 1',
      'Go to next page',
      'Go to last page',
    ]);
  });
});
