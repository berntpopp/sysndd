interface AxiosLikeError {
  response?: {
    data?: {
      message?: unknown;
      error?: unknown;
      // RFC 9457 problem+json (application/problem+json) returned by the API's
      // errorHandler for thrown errors — these carry no message/error key.
      detail?: unknown;
      title?: unknown;
    };
  };
  message?: unknown;
}

function unwrapMessageValue(value: unknown): string | undefined {
  if (typeof value === 'string') {
    return value.trim() ? value : undefined;
  }

  if (Array.isArray(value)) {
    return value.find((item): item is string => typeof item === 'string' && item.trim() !== '');
  }

  return undefined;
}

function isObject(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null;
}

/** HTTP status of a failed request, also when the error was wrapped with `cause`. */
function apiErrorStatus(err: unknown): number | undefined {
  if (!isObject(err)) return undefined;
  const status = (err as { response?: { status?: unknown } }).response?.status;
  return typeof status === 'number' ? status : apiErrorStatus((err as { cause?: unknown }).cause);
}

/**
 * True when the server refused because the record is no longer what the page
 * showed: somebody else decided on it (409) or it is gone (404). Trying again
 * cannot help; the page has to load the current state.
 */
export function isOutdatedRecordError(err: unknown): boolean {
  const status = apiErrorStatus(err);
  return status === 409 || status === 404;
}

/** Some handlers answer with plain text. An HTML page of a proxy is not a message. */
function plainTextBody(data: unknown): string | undefined {
  const text = unwrapMessageValue(data)?.trim();
  return text && text.length <= 300 && !text.startsWith('<') ? text : undefined;
}

export function extractApiErrorMessage(err: unknown, fallback: string): string {
  if (!isObject(err)) {
    return fallback;
  }

  const apiError = err as AxiosLikeError;

  return (
    unwrapMessageValue(apiError.response?.data?.message) ??
    unwrapMessageValue(apiError.response?.data?.error) ??
    unwrapMessageValue(apiError.response?.data?.detail) ??
    unwrapMessageValue(apiError.response?.data?.title) ??
    plainTextBody(apiError.response?.data) ??
    unwrapMessageValue(apiError.message) ??
    fallback
  );
}
