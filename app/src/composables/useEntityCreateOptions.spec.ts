import { describe, it, expect } from 'vitest';
import { flattenTreeOptions } from './useEntityCreateOptions';

describe('flattenTreeOptions', () => {
  it('flattens nested children into a single value/text list (depth-first)', () => {
    const result = flattenTreeOptions([
      { id: 1, label: 'A', children: [{ id: 2, label: 'B' }] },
      { id: 3, label: 'C' },
    ] as never);

    expect(result).toEqual([
      { value: 1, text: 'A' },
      { value: 2, text: 'B' },
      { value: 3, text: 'C' },
    ]);
  });

  it('returns an empty list for empty input', () => {
    expect(flattenTreeOptions([])).toEqual([]);
  });
});
