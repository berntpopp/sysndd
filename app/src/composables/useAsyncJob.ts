import type { Ref, ComputedRef } from 'vue';
import { ref, computed, onUnmounted } from 'vue';
import { useIntervalFn } from '@vueuse/core';
import { apiClient, isApiError, unwrapScalar } from '@/api/client';
import { extractApiErrorMessage } from '@/utils/api-errors';
import type { JobStatus } from '@/utils/jobStatus';

export type { JobStatus };

/**
 * Progress information for an async job
 */
export interface JobProgress {
  current: number;
  total: number;
}

interface JobStatusPayload {
  status?: string | string[];
  step?: string | string[];
  progress?: {
    current?: number | string | Array<number | string>;
    total?: number | string | Array<number | string>;
  };
  error?: string | { message?: string | string[] };
}

/**
 * Failed status requests in a row before the job's status counts as unknown.
 * With the growing pauses between them this bridges a few minutes, enough for an
 * API restart or a database restore.
 */
const MAX_POLL_FAILURES = 10;
/** Longest pause between two attempts, in polling intervals. */
const MAX_POLL_PAUSE = 8;

/**
 * Bootstrap variant type for progress bars
 */
export type ProgressVariant = 'primary' | 'success' | 'warning' | 'danger';

/**
 * Options for the useAsyncJob composable
 */
export interface UseAsyncJobOptions {
  /**
   * Polling interval in milliseconds (default: 3000)
   */
  pollingInterval?: number;
  /**
   * Elapsed time update interval in milliseconds (default: 1000)
   */
  timerInterval?: number;
}

/**
 * Return type for the useAsyncJob composable
 */
export interface UseAsyncJobReturn {
  // State
  jobId: Ref<string | null>;
  status: Ref<JobStatus>;
  step: Ref<string>;
  progress: Ref<JobProgress>;
  error: Ref<string | null>;
  elapsedSeconds: Ref<number>;

  // Computed
  hasRealProgress: ComputedRef<boolean>;
  progressPercent: ComputedRef<number | null>;
  elapsedTimeDisplay: ComputedRef<string>;
  progressVariant: ComputedRef<ProgressVariant>;
  statusBadgeClass: ComputedRef<string>;
  isLoading: ComputedRef<boolean>;
  isPolling: ComputedRef<boolean>;
  /** The API does not know the job (404), so asking again is pointless. */
  isMissing: Ref<boolean>;

  // Methods
  startJob: (newJobId: string) => void;
  stopPolling: () => void;
  reset: () => void;
}

/**
 * Composable for managing async job state with polling, progress tracking, and cleanup.
 *
 * Extracted from ManageAnnotations.vue pattern. Uses VueUse useIntervalFn for
 * automatic cleanup on component unmount.
 *
 * @param statusEndpoint - Function that returns the polling URL given a job ID
 * @param options - Optional configuration for polling intervals
 * @returns Reactive state, computed properties, and control methods
 *
 * @example
 * ```ts
 * const { startJob, status, progress, elapsedTimeDisplay, stopPolling } = useAsyncJob(
 *   (jobId) => `/api/jobs/${encodeURIComponent(jobId)}/status`
 * );
 *
 * // Start tracking a job
 * const response = await submitSomeJob();
 * startJob(response.job_id);
 *
 * // In template:
 * // <BProgress :value="hasRealProgress ? progressPercent : 100" :striped="!hasRealProgress" />
 * // <span>{{ elapsedTimeDisplay }}</span>
 * ```
 */
export function useAsyncJob(
  statusEndpoint: (jobId: string) => string,
  options: UseAsyncJobOptions = {}
): UseAsyncJobReturn {
  const { pollingInterval = 3000, timerInterval = 1000 } = options;

  // Reactive state
  const jobId = ref<string | null>(null);
  const status = ref<JobStatus>('idle');
  const step = ref<string>('');
  const progress = ref<JobProgress>({ current: 0, total: 0 });
  const error = ref<string | null>(null);
  const startTime = ref<number | null>(null);
  const elapsedSeconds = ref<number>(0);
  const isMissing = ref(false);

  // Request-ownership generation (#535 S5b). Bumped whenever the tracked job
  // changes or polling is cancelled (startJob / stopPolling / reset / unmount),
  // so an in-flight poll whose response arrives after the job changed is ignored
  // and cannot stop/fail the new job. `inFlightGeneration` provides single-flight
  // per generation so two overlapping polls of the SAME job cannot let an older
  // response overwrite a terminal result.
  let pollGeneration = 0;
  let inFlightGeneration: number | null = null;

  // Failed polls in a row, and how many ticks to sit out before the next try.
  let pollFailures = 0;
  let ticksToSkip = 0;

  // Polling controls (VueUse auto-cleanup on unmount via tryOnCleanup)
  const {
    pause: pausePolling,
    resume: resumePolling,
    isActive: pollingActive,
  } = useIntervalFn(
    async () => {
      if (!jobId.value) return;
      if (ticksToSkip > 0) {
        ticksToSkip -= 1;
        return;
      }
      await checkJobStatus();
    },
    pollingInterval,
    { immediate: false }
  );

  // Elapsed time counter (VueUse auto-cleanup on unmount via tryOnCleanup)
  const { pause: pauseTimer, resume: resumeTimer } = useIntervalFn(
    () => {
      if (startTime.value) {
        elapsedSeconds.value = Math.floor((Date.now() - startTime.value) / 1000);
      }
    },
    timerInterval,
    { immediate: false }
  );

  // Computed properties

  /**
   * Whether the job has real progress information (total > 0)
   */
  const hasRealProgress = computed<boolean>(() => progress.value.total > 0);

  /**
   * Progress percentage (0-100) or null if no progress data
   */
  const progressPercent = computed<number | null>(() => {
    if (progress.value.total > 0) {
      return Math.round((progress.value.current / progress.value.total) * 100);
    }
    return null;
  });

  /**
   * Elapsed time formatted as "Xm Ys" or "Ys"
   */
  const elapsedTimeDisplay = computed<string>(() => {
    const mins = Math.floor(elapsedSeconds.value / 60);
    const secs = elapsedSeconds.value % 60;
    if (mins > 0) {
      return `${mins}m ${secs}s`;
    }
    return `${secs}s`;
  });

  /**
   * Bootstrap variant for progress bar based on status
   */
  const progressVariant = computed<ProgressVariant>(() => {
    if (status.value === 'failed') return 'danger';
    if (status.value === 'completed') return 'success';
    if (status.value === 'cancelled' || status.value === 'unknown') return 'warning';
    return 'primary';
  });

  /**
   * Bootstrap badge class based on status
   */
  const statusBadgeClass = computed<string>(() => {
    const classes: Record<JobStatus, string> = {
      idle: 'bg-secondary',
      accepted: 'bg-info',
      running: 'bg-primary',
      completed: 'bg-success',
      failed: 'bg-danger',
      cancelled: 'bg-secondary',
      unknown: 'bg-warning text-dark',
    };
    return classes[status.value] || 'bg-secondary';
  });

  /**
   * Whether the job is currently loading (accepted or running)
   */
  const isLoading = computed<boolean>(
    () => status.value === 'accepted' || status.value === 'running'
  );

  /**
   * Whether polling is currently active
   */
  const isPolling = computed<boolean>(() => pollingActive.value);

  // Methods

  /** Ends the tracking without a result from the job. */
  function giveUp(message: string): void {
    stopPolling();
    error.value = message;
    status.value = 'unknown';
  }

  /**
   * A failed status request says nothing about the job. Only a definite answer
   * ends the tracking at once; anything else is retried with growing pauses.
   * @param noAnswer the request succeeded, but the answer is not from the API
   */
  function handlePollError(err: unknown, noAnswer = false): void {
    const httpStatus = isApiError(err) ? err.response?.status : undefined;
    if (httpStatus === 404) {
      isMissing.value = true;
      giveUp(extractApiErrorMessage(err, 'Job not found'));
      return;
    }
    const isTemporary =
      isApiError(err) && (httpStatus === undefined || httpStatus >= 500 || httpStatus === 429);
    if (noAnswer || isTemporary) {
      pollFailures += 1;
      if (pollFailures < MAX_POLL_FAILURES) {
        ticksToSkip = Math.min(2 ** (pollFailures - 1), MAX_POLL_PAUSE) - 1;
        step.value = 'The job status is temporarily unavailable, trying again...';
        return;
      }
    }
    giveUp(
      'The job status could not be checked. The job may still be running; check the job history.'
    );
  }

  /**
   * Check job status from the API
   */
  async function checkJobStatus(): Promise<void> {
    if (!jobId.value) return;

    const myGen = pollGeneration;
    // Single-flight per generation: if a poll for this job generation is already
    // in flight, skip this tick (a newer job generation is always allowed through).
    if (inFlightGeneration === myGen) return;
    inFlightGeneration = myGen;

    try {
      // Auth for polling is injected by the shared api client interceptor.
      // Durable job state means polling no longer depends on sticky-session
      // routing or container-local ownership.
      const data = await apiClient.get<JobStatusPayload>(statusEndpoint(jobId.value));

      // Ignore a response that arrived after the tracked job changed or polling
      // was cancelled — it must not mutate state or stop the new job's polling.
      if (myGen !== pollGeneration) return;

      const nextStatus = unwrapScalar(data?.status);
      if (data?.error !== 'JOB_NOT_FOUND' && typeof nextStatus !== 'string') {
        // Without the API, the web server answers with the page of the app.
        handlePollError(undefined, true);
        return;
      }
      pollFailures = 0;

      if (data.error === 'JOB_NOT_FOUND') {
        isMissing.value = true;
        giveUp('Job not found');
        return;
      }

      // Handle R/Plumber array wrapping
      status.value = nextStatus as JobStatus;
      const stepValue = unwrapScalar(data.step);
      if (stepValue) {
        step.value = String(stepValue);
      }

      // Update progress if provided (unwrap R/Plumber array wrapping)
      if (data.progress) {
        progress.value = {
          current: Number(unwrapScalar(data.progress.current)) || 0,
          total: Number(unwrapScalar(data.progress.total)) || 0,
        };
      }

      // Handle terminal states
      if (['completed', 'failed', 'cancelled'].includes(status.value)) {
        stopPolling();
        if (status.value !== 'completed') {
          error.value =
            typeof data.error === 'string'
              ? data.error
              : unwrapScalar(data.error?.message) || `Job ${status.value}`;
        }
      }
    } catch (err) {
      // A stale poll's rejection must not fail or stop the new job.
      if (myGen !== pollGeneration) return;
      handlePollError(err);
    } finally {
      // Release single-flight only if this poll still owns the generation slot.
      if (inFlightGeneration === myGen) inFlightGeneration = null;
    }
  }

  function clearPollErrors(): void {
    pollFailures = 0;
    ticksToSkip = 0;
    isMissing.value = false;
  }

  /**
   * Start tracking a job by its ID
   */
  function startJob(newJobId: string): void {
    // New job → new generation, so a poll still in flight for the previous job
    // is ignored when it resolves and cannot touch this job's state.
    pollGeneration += 1;
    jobId.value = newJobId;
    status.value = 'accepted';
    step.value = 'Job submitted, starting...';
    error.value = null;
    progress.value = { current: 0, total: 0 };
    startTime.value = Date.now();
    elapsedSeconds.value = 0;
    clearPollErrors();

    resumePolling();
    resumeTimer();
  }

  /**
   * Stop all polling and timers
   */
  function stopPolling(): void {
    // Cancellation (public stop, terminal state, reset, or unmount) invalidates
    // any in-flight poll: bumping the generation makes its late response a no-op
    // so it cannot re-mutate state or resume/stop the shared interval.
    pollGeneration += 1;
    pausePolling();
    pauseTimer();
  }

  /**
   * Reset all state to initial values
   */
  function reset(): void {
    stopPolling();
    jobId.value = null;
    status.value = 'idle';
    step.value = '';
    progress.value = { current: 0, total: 0 };
    error.value = null;
    startTime.value = null;
    elapsedSeconds.value = 0;
    clearPollErrors();
  }

  // Cleanup on unmount as a safety net (VueUse already handles interval cleanup)
  onUnmounted(() => {
    stopPolling();
  });

  return {
    // State
    jobId,
    status,
    step,
    progress,
    error,
    elapsedSeconds,

    // Computed
    hasRealProgress,
    progressPercent,
    elapsedTimeDisplay,
    progressVariant,
    statusBadgeClass,
    isLoading,
    isPolling,
    isMissing,

    // Methods
    startJob,
    stopPolling,
    reset,
  };
}

export default useAsyncJob;
