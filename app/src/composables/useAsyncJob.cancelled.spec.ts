// useAsyncJob.cancelled.spec.ts
//
// An administrator can cancel a job through the API while somebody watches it.
// Everything that follows a job has to clean up then, like after a failure.

import { flushPromises, mount } from '@vue/test-utils';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import { computed, nextTick, ref } from 'vue';

import { useBackupJobs } from '@/views/admin/composables/useBackupJobs';
import { useLlmRegenerationJobs } from '@/views/admin/useLlmRegenerationJobs';
import ManageNDDScore from '@/views/admin/ManageNDDScore.vue';
import ManageOntologyMappings from '@/views/admin/ManageOntologyMappings.vue';
import ComparisonsRefreshCard from '@/components/annotations/ComparisonsRefreshCard.vue';
import PublicationRefreshCard from '@/components/annotations/PublicationRefreshCard.vue';
import { fetchNddScoreStatus } from '@/api/nddscore_admin';
import { fetchOntologyMappingStatus } from '@/api/ontology_mapping_admin';
import { useAnnotationJobReactions } from './annotations/useAnnotationJobReactions';
import type { JobStatus, UseAsyncJobReturn } from './useAsyncJob';

const { jobs } = vi.hoisted(() => ({ jobs: [] as unknown[] }));

function fakeJob(): UseAsyncJobReturn {
  const status = ref<JobStatus>('idle');
  const job = {
    jobId: ref<string | null>(null),
    status,
    step: ref(''),
    progress: ref({ current: 0, total: 0 }),
    error: ref<string | null>(null),
    isMissing: ref(false),
    elapsedSeconds: ref(0),
    hasRealProgress: computed(() => false),
    progressPercent: computed(() => null),
    elapsedTimeDisplay: computed(() => '0s'),
    progressVariant: computed(() => 'primary' as const),
    statusBadgeClass: computed(() => ''),
    isLoading: computed(() => status.value === 'accepted' || status.value === 'running'),
    isPolling: computed(() => false),
    startJob: (id: string) => {
      job.jobId.value = id;
      status.value = 'running';
    },
    stopPolling: () => {},
    reset: () => {},
  };
  return job;
}

vi.mock('./useAsyncJob', () => ({
  useAsyncJob: () => {
    const job = fakeJob();
    jobs.push(job);
    return job;
  },
}));
vi.mock('@/api/nddscore_admin', async (original) => ({
  ...(await original<typeof import('@/api/nddscore_admin')>()),
  fetchNddScoreStatus: vi.fn().mockResolvedValue({}),
}));
vi.mock('@/api/ontology_mapping_admin', () => ({
  fetchOntologyMappingStatus: vi
    .fn()
    .mockResolvedValue({ latest: null, history: [], build_exists: false }),
  submitOntologyMappingRefresh: vi.fn(),
}));

async function cancel(job: unknown) {
  const watched = job as UseAsyncJobReturn;
  watched.error.value = 'Job was cancelled';
  watched.status.value = 'cancelled';
  await nextTick();
}

beforeEach(() => {
  jobs.length = 0;
  sessionStorage.clear();
});

describe('a cancelled job', () => {
  it('is reported for backups and restores', async () => {
    const onToast = vi.fn();
    const { backupJob, restoreJob } = useBackupJobs({ onRefresh: vi.fn(), onToast });
    await cancel(backupJob);
    await cancel(restoreJob);
    expect(onToast.mock.calls.map(([message]) => message)).toEqual([
      'Job was cancelled',
      'Job was cancelled',
    ]);
  });

  it('is reported for every annotation job and reloads the history', async () => {
    const makeToast = vi.fn();
    const jobHistory = vi.fn();
    const tracked = {
      ontologyJob: fakeJob(),
      forceApplyJob: fakeJob(),
      hgncJob: fakeJob(),
      comparisonsJob: fakeJob(),
      publicationRefreshJob: fakeJob(),
    };
    useAnnotationJobReactions({
      ...tracked,
      ontologyBlocked: ref(null),
      forceApplyUserOptions: ref([]),
      loadingForceApplyUsers: ref(false),
      makeToast,
      reload: {
        annotationDates: vi.fn(),
        jobHistory,
        publicationStats: vi.fn(),
        filteredCount: vi.fn(),
        comparisonsMetadata: vi.fn(),
      },
    });
    for (const job of Object.values(tracked)) await cancel(job);
    expect(makeToast).toHaveBeenCalledTimes(5);
    expect(jobHistory).toHaveBeenCalledTimes(5);
  });

  it('is forgotten by the LLM view, so a reload does not resume it', async () => {
    const feedback = ref('');
    const regeneration = useLlmRegenerationJobs(
      { makeToast: vi.fn(), fetchCacheStats: vi.fn() },
      { regenerationFeedback: feedback, regenerationFeedbackVariant: ref('info') }
    );
    regeneration.startRegenerationTrackers(
      {
        status: 'accepted',
        results: { functional: { job_id: 'f-1' }, phenotype: { job_id: 'p-1' } },
      } as unknown as Parameters<typeof regeneration.startRegenerationTrackers>[0],
      'all'
    );
    await nextTick();
    expect(JSON.stringify({ ...sessionStorage })).toContain('f-1');

    await cancel(regeneration.functionalRegenerationJob);
    await cancel(regeneration.phenotypeRegenerationJob);
    expect(JSON.stringify({ ...sessionStorage })).not.toMatch(/f-1|p-1/);
    expect(feedback.value).toBe('Job was cancelled');
  });

  it.each([
    ['NDDScore', ManageNDDScore, fetchNddScoreStatus],
    ['ontology mappings', ManageOntologyMappings, fetchOntologyMappingStatus],
  ])('reloads the %s status', async (_name, view, fetchStatus) => {
    const wrapper = mount(view as typeof ManageNDDScore);
    await flushPromises();
    const before = vi.mocked(fetchStatus).mock.calls.length;
    await cancel(jobs[0]);
    expect(vi.mocked(fetchStatus).mock.calls.length).toBe(before + 1);
    wrapper.unmount();
  });

  it.each([
    ['comparisons', ComparisonsRefreshCard],
    ['publications', PublicationRefreshCard],
  ])('shows its message on the %s card', async (_name, card) => {
    const job = fakeJob();
    const wrapper = mount(card as typeof ComparisonsRefreshCard, {
      props: { job, metadata: {}, stats: { total: null } } as unknown as InstanceType<
        typeof ComparisonsRefreshCard
      >['$props'],
    });
    job.startJob('job-1');
    await cancel(job);
    expect(wrapper.text()).toContain('Job was cancelled');
    wrapper.unmount();
  });
});
