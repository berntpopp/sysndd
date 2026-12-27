import { flushPromises } from '@vue/test-utils';
import { ref } from 'vue';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import type { JobStatus } from '@/utils/jobStatus';

vi.mock('@/composables/useAsyncJob', () => ({
  useAsyncJob: () => {
    const jobId = ref<string | null>(null);
    return {
      jobId,
      status: ref<JobStatus>('idle'),
      error: ref<string | null>(null),
      isLoading: ref(false),
      isMissing: ref(false),
      startJob: (id: string) => (jobId.value = id),
      reset: vi.fn(),
    };
  },
}));

import { useLlmRegenerationJobs } from './useLlmRegenerationJobs';

const STORAGE_KEY = 'sysndd.llm.activeRegenerationJobs.v1';
const makeToast = vi.fn();
const setup = () => {
  const regenerationFeedback = ref('');
  const jobs = useLlmRegenerationJobs(
    { makeToast, fetchCacheStats: vi.fn().mockResolvedValue(undefined) },
    { regenerationFeedback, regenerationFeedbackVariant: ref('info') }
  );
  jobs.rehydrateRegenerationJobs();
  return { job: jobs.functionalRegenerationJob, regenerationFeedback };
};

describe('useLlmRegenerationJobs', () => {
  beforeEach(() => {
    makeToast.mockClear();
    sessionStorage.setItem(STORAGE_KEY, JSON.stringify({ functional: 'job-1' }));
  });

  it('keeps an unreachable job, so the next visit resumes tracking it', async () => {
    const { job } = setup();
    job.status.value = 'unknown';
    await flushPromises();
    expect(makeToast).toHaveBeenCalledWith(expect.any(String), 'Job status unknown', 'warning');
    expect(sessionStorage.getItem(STORAGE_KEY)).toContain('job-1');
  });

  it('forgets a job the API no longer has', async () => {
    const { job } = setup();
    job.isMissing.value = true;
    job.status.value = 'unknown';
    await flushPromises();
    expect(sessionStorage.getItem(STORAGE_KEY)).toBeNull();
  });

  it('forgets a failed job and shows its error', async () => {
    const { job, regenerationFeedback } = setup();
    job.error.value = 'quota exceeded';
    job.status.value = 'failed';
    await flushPromises();
    expect(regenerationFeedback.value).toBe('quota exceeded');
    expect(makeToast).toHaveBeenCalledWith('quota exceeded', 'Error', 'danger');
    expect(sessionStorage.getItem(STORAGE_KEY)).toBeNull();
  });
});
