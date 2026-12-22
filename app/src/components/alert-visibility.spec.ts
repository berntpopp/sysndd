// app/src/components/alert-visibility.spec.ts
/**
 * `BAlert` renders nothing unless `model-value` (or `show`) is true, also when
 * its own `v-if` is true, so an error message without it is never seen. It
 * emits `close`, not `dismissed`, when the reader closes it.
 */
import { describe, expect, it } from 'vitest';

const sources = import.meta.glob<string>('../**/*.vue', {
  query: '?raw',
  import: 'default',
  eager: true,
});

describe('BAlert usage', () => {
  const alerts = Object.entries(sources).flatMap(([file, source]) =>
    [...source.matchAll(/<BAlert\b[^>]*>/g)].map(([tag]) => ({ file, tag }))
  );

  it('finds the alerts of the app', () => {
    expect(alerts.length).toBeGreaterThan(20);
  });

  it('every alert states when it is visible', () => {
    expect(alerts.filter(({ tag }) => !/model-value=|v-model|\bshow\b/.test(tag))).toEqual([]);
  });

  it('no alert listens to an event that BAlert does not emit', () => {
    expect(alerts.filter(({ tag }) => tag.includes('@dismissed'))).toEqual([]);
  });
});
