import { describe, expect, it, vi } from 'vitest';
import { useEditSession } from '../useEditSession';

function deferred<T = void>() {
  let resolve!: (value: T) => void;
  let reject!: (reason: unknown) => void;
  const promise = new Promise<T>((res, rej) => {
    resolve = res;
    reject = rej;
  });
  return { promise, resolve, reject };
}

describe('useEditSession', () => {
  it('saves the target captured at open time', async () => {
    const session = useEditSession<{ id: number }>();
    await session.open({ id: 7 }, async () => undefined);
    const write = vi.fn().mockResolvedValue(undefined);

    await expect(session.save(write)).resolves.toBe(true);
    expect(write).toHaveBeenCalledWith({ id: 7 });
  });

  it('refuses to save before a load, during it, and after it failed', async () => {
    const session = useEditSession<number>();
    const write = vi.fn();
    await expect(session.save(write)).resolves.toBe(false);

    const load = deferred();
    const opening = session.open(1, () => load.promise);
    expect(session.loading.value).toBe(true);
    await expect(session.save(write)).resolves.toBe(false);

    load.reject(new Error('500'));
    await expect(opening).rejects.toThrow('500');
    expect(session.failed.value).toBe(true);
    await expect(session.save(write)).resolves.toBe(false);
    expect(write).not.toHaveBeenCalled();
  });

  it('lets the newest open win and reports the older one as superseded', async () => {
    const session = useEditSession<string>();
    const slow = deferred();
    const first = session.open('a', () => slow.promise);
    await expect(session.open('b', async () => undefined)).resolves.toBe(true);

    slow.reject(new Error('late failure'));
    await expect(first).resolves.toBe(false);
    expect(session.target.value).toBe('b');
    expect(session.canSave.value).toBe(true);
  });

  it('runs one save at a time and cannot be retargeted or closed while saving', async () => {
    const session = useEditSession<string>();
    await session.open('a', async () => undefined);
    const pending = deferred();
    const write = vi.fn(() => pending.promise);

    const saving = session.save(write);
    await expect(session.save(write)).resolves.toBe(false);
    await expect(session.open('b', async () => undefined)).resolves.toBe(false);
    expect(session.close()).toBe(false);
    expect(session.target.value).toBe('a');

    pending.resolve();
    await expect(saving).resolves.toBe(true);
    expect(write).toHaveBeenCalledOnce();
  });

  it('stays open for a retry after a failed save', async () => {
    const session = useEditSession<string>();
    await session.open('a', async () => undefined);
    const write = vi.fn().mockRejectedValueOnce(new Error('503')).mockResolvedValueOnce(undefined);

    await expect(session.save(write)).rejects.toThrow('503');
    expect(session.canSave.value).toBe(true);
    await expect(session.save(write)).resolves.toBe(true);
    expect(write).toHaveBeenNthCalledWith(2, 'a');
  });

  it('close aborts the running load', async () => {
    const session = useEditSession<string>();
    const load = deferred();
    let signal: AbortSignal | undefined;
    const opening = session.open('a', (_target, request) => {
      signal = request.signal;
      return load.promise;
    });

    expect(session.close()).toBe(true);
    expect(signal?.aborted).toBe(true);
    load.resolve();
    await expect(opening).resolves.toBe(false);
    expect(session.phase.value).toBe('idle');
  });
});
