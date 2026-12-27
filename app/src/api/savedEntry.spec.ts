import { describe, expect, it } from 'vitest';
import { savedEntryId } from './savedEntry';

describe('savedEntryId', () => {
  it.each([
    ['a bare id', { entry: 42 }],
    ['an unboxed Plumber scalar', { entry: [42] }],
    ['a string id', { entry: '42' }],
    ['an object', { entry: { review_id: 42 } }],
    ['a one-row tibble', { entry: [{ review_id: 42 }] }],
    ['a tibble with an unboxed column', { entry: [{ review_id: [42] }] }],
  ])('reads %s', (_label, response) => {
    expect(savedEntryId(response, 'review_id')).toBe(42);
  });

  it.each([
    ['no response', undefined],
    ['no entry', { status: 200 }],
    ['NA', { entry: 'NA' }],
    ['null', { entry: null }],
    ['an empty list', { entry: [] }],
    ['another id field', { entry: { status_id: 42 } }],
  ])('returns null for %s', (_label, response) => {
    expect(savedEntryId(response, 'review_id')).toBeNull();
  });
});
