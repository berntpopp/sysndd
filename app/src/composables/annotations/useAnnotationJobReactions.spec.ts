import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { flushPromises } from '@vue/test-utils';
import { ref } from 'vue';
import type { JobStatus } from '@/utils/jobStatus';

const { fetchOntologyJobResult, fetchForceApplyUsers } = vi.hoisted(() => ({
  fetchOntologyJobResult: vi.fn(),
  fetchForceApplyUsers: vi.fn(),
}));
vi.mock('./useAnnotationsApi', () => ({ fetchOntologyJobResult, fetchForceApplyUsers }));

import { withSetup } from '@/test-utils';
import {
  useAnnotationJobReactions,
  type AnnotationJobReactionDeps,
} from './useAnnotationJobReactions';

const createJob = () => ({
  jobId: ref<string | null>('job-1'),
  status: ref<JobStatus>('running'),
  error: ref<string | null>(null),
});

const makeToast = vi.fn();
let unmount: () => void;
let ontologyJob: ReturnType<typeof createJob>;
let hgncJob: ReturnType<typeof createJob>;
let reload: Record<string, ReturnType<typeof vi.fn>>;

beforeEach(() => {
  vi.clearAllMocks();
  ontologyJob = createJob();
  hgncJob = createJob();
  reload = {
    annotationDates: vi.fn(),
    jobHistory: vi.fn(),
    publicationStats: vi.fn(),
    filteredCount: vi.fn(),
    comparisonsMetadata: vi.fn(),
  };
  const [, app] = withSetup(() =>
    useAnnotationJobReactions({
      ontologyJob,
      forceApplyJob: createJob(),
      hgncJob,
      comparisonsJob: createJob(),
      publicationRefreshJob: createJob(),
      ontologyBlocked: ref(null),
      forceApplyUserOptions: ref([]),
      loadingForceApplyUsers: ref(false),
      makeToast,
      reload,
    } as unknown as AnnotationJobReactionDeps)
  );
  unmount = () => app.unmount();
});

afterEach(() => unmount());

describe('useAnnotationJobReactions', () => {
  it('confirms an ontology update whose result was read', async () => {
    fetchOntologyJobResult.mockResolvedValue({ kind: 'ok', autoFixesApplied: 0 });
    ontologyJob.status.value = 'completed';
    await flushPromises();
    expect(makeToast).toHaveBeenCalledExactlyOnceWith(
      'Ontology annotations updated successfully',
      'Success',
      'success'
    );
  });

  it('does not claim success when the result cannot be read, as the update may be blocked', async () => {
    fetchOntologyJobResult.mockRejectedValue(new Error('timeout'));
    ontologyJob.status.value = 'completed';
    await flushPromises();
    expect(makeToast).toHaveBeenCalledExactlyOnceWith(
      expect.stringContaining('result could not be loaded'),
      'Result unavailable',
      'warning'
    );
    expect(reload.jobHistory).toHaveBeenCalled();
  });

  it.each([
    ['failed', 'boom', 'Error', 'danger'],
    ['cancelled', 'Job was cancelled', 'Cancelled', 'warning'],
    ['unknown', 'not reachable', 'Job status unknown', 'warning'],
  ] as const)('reports a job that ended as %s', async (status, message, title, variant) => {
    hgncJob.error.value = message;
    hgncJob.status.value = status;
    await flushPromises();
    expect(makeToast).toHaveBeenCalledExactlyOnceWith(message, title, variant);
    expect(reload.jobHistory).toHaveBeenCalled();
    expect(reload.annotationDates).not.toHaveBeenCalled();
  });
});
