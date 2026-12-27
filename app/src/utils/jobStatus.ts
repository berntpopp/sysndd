// utils/jobStatus.ts

/**
 * `unknown` is not a result of the job. The page could not find out what became
 * of it, so it must not be presented as a failure: the job may still be running
 * or may have completed.
 */
export type JobStatus =
  'idle' | 'accepted' | 'running' | 'completed' | 'failed' | 'cancelled' | 'unknown';

export interface JobNotice {
  message: string;
  title: string;
  variant: 'danger' | 'warning';
}

/** Toast for a job that ended without a confirmed success; null in every other state. */
export function unsuccessfulJobNotice(
  job: { status: { value: JobStatus }; error: { value: string | null } },
  failMessage: string
): JobNotice | null {
  const message = job.error.value;
  switch (job.status.value) {
    case 'failed':
      return { message: message || failMessage, title: 'Error', variant: 'danger' };
    case 'cancelled':
      return {
        message: message || 'The job was cancelled.',
        title: 'Cancelled',
        variant: 'warning',
      };
    case 'unknown':
      return {
        message: message || 'The result of the job is not known. Check the job history.',
        title: 'Job status unknown',
        variant: 'warning',
      };
    default:
      return null;
  }
}
