// app/src/utils/mailNotice.ts
//
// Account and assignment routes save first and send the mail afterwards. When
// the mail fails they still answer 200, with `email_sent: false` or the names in
// `email_failed`, so every caller has to look and tell the person who clicked.

import { unwrapScalar } from '@/utils/apiUtils';

/** Fields of a response that saved something and then tried to send a mail. */
export interface MailResult {
  /** The API sends R scalars as one-element arrays. Absent when no mail was due. */
  email_sent?: boolean | boolean[];
  email_error?: string | string[];
}

export function mailFailed(result: MailResult | null | undefined): boolean {
  return unwrapScalar(result?.email_sent) === false;
}

/** Names from an R character vector, which may be missing, a string or an array. */
export function mailFailedNames(names: string | string[] | null | undefined): string[] {
  if (names == null) return [];
  return Array.isArray(names) ? names : [names];
}

/** What to do about approved users who do not know that they can sign in. */
export function approvalMailWarning(names: string[]): string {
  return (
    `The account is active, but no email could be sent to ${names.join(', ')}. ` +
    'Please contact them: they can choose a password with "Forgot your password?" on the login page.'
  );
}
