import { mount } from '@vue/test-utils';
import { BBadge, BButton } from 'bootstrap-vue-next';
import { describe, expect, it } from 'vitest';
import ReReviewAssignmentTable from './ReReviewAssignmentTable.vue';

const progress = {
  re_review_review_saved: 0,
  re_review_status_saved: 0,
  re_review_submitted: 0,
  re_review_approved: 0,
  entity_count: 14,
};

function mountTable() {
  return mount(ReReviewAssignmentTable, {
    props: {
      filter: null,
      userFilter: null,
      assignmentFilter: null,
      userIdAssignment: 0,
      userFilterOptions: [],
      assignmentFilterOptions: [],
      userOptions: [],
      filteredCount: 2,
      paginatedItems: [
        { user_id: 4, user_name: 'curator_one', re_review_batch: 12, batch_name: null },
        { user_id: null, user_name: null, re_review_batch: 13, batch_name: 'Spring check' },
      ].map((row) => ({ ...row, ...progress })),
      loading: false,
      perPage: 25,
      currentPage: 1,
      pageOptions: [25],
      totalRows: 2,
      sortBy: [{ key: 're_review_batch', order: 'asc' as const }],
    },
    global: {
      components: { BBadge, BButton },
      stubs: {
        TableSearchInput: true,
        TablePaginationControls: true,
        ReReviewAssignmentMobileRows: true,
        BTooltip: true,
      },
    },
  });
}

describe('ReReviewAssignmentTable', () => {
  it('shows the name of a batch, and "Unnamed" for one without', () => {
    const wrapper = mountTable();
    expect(wrapper.findAll('thead th').map((cell) => cell.text())).toContain('Name');
    const [unnamed, named] = wrapper.findAll('tbody tr');
    expect(unnamed.text()).toContain('Unnamed');
    expect(named.text()).toContain('Spring check');
  });

  it('offers only Recalculate for a batch without a user', async () => {
    const wrapper = mountTable();
    const [assigned, waiting] = wrapper.findAll('tbody tr');
    expect(waiting.text()).toContain('Unassigned');
    expect(waiting.findAll('button').map((item) => item.attributes('aria-label'))).toEqual([
      'Recalculate batch 13',
    ]);
    expect(assigned.findAll('button').map((item) => item.attributes('aria-label'))).toEqual([
      'Reassign batch 12',
      'Unassign batch 12',
    ]);
    await waiting.get('button').trigger('click');
    expect(wrapper.emitted('open-recalculate')?.[0]).toMatchObject([{ re_review_batch: 13 }]);
  });
});
