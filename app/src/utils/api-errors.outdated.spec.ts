import { expect, it } from 'vitest';
import { isOutdatedRecordError } from './api-errors';

it.each([
  [409, true],
  [404, true],
  [400, false],
  [403, false],
  [500, false],
])('treats status %i as an outdated record: %s', (status, expected) => {
  const error = Object.assign(new Error(), { isAxiosError: true, response: { status } });
  expect(isOutdatedRecordError(error)).toBe(expected);
  expect(isOutdatedRecordError(new Error('wrapped', { cause: error }))).toBe(expected);
});
