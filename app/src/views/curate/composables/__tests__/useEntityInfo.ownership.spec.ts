import { beforeEach, describe, expect, it, vi } from 'vitest';

const {
  getEntityPhenotypesMock,
  getEntityPublicationsMock,
  getEntityReviewMock,
  getEntityVariationMock,
  listEntitiesMock,
} = vi.hoisted(() => ({
  getEntityPhenotypesMock: vi.fn(),
  getEntityPublicationsMock: vi.fn(),
  getEntityReviewMock: vi.fn(),
  getEntityVariationMock: vi.fn(),
  listEntitiesMock: vi.fn(),
}));

vi.mock('@/api/entity', async (importOriginal) => {
  const actual = await importOriginal<typeof import('@/api/entity')>();
  return {
    ...actual,
    getEntityPhenotypes: getEntityPhenotypesMock,
    getEntityPublications: getEntityPublicationsMock,
    getEntityReview: getEntityReviewMock,
    getEntityVariation: getEntityVariationMock,
    listEntities: listEntitiesMock,
  };
});

import { useEntityInfo } from '../useEntityInfo';

function deferred<T>() {
  let resolve!: (value: T) => void;
  let reject!: (reason: unknown) => void;
  const promise = new Promise<T>((done, fail) => {
    resolve = done;
    reject = fail;
  });
  return { promise, resolve, reject };
}

describe('useEntityInfo request ownership', () => {
  beforeEach(() => {
    vi.clearAllMocks();
    getEntityPhenotypesMock.mockResolvedValue([]);
    getEntityPublicationsMock.mockResolvedValue([]);
    getEntityVariationMock.mockResolvedValue([]);
  });

  it('loads a missing ("NA") review text as empty text', async () => {
    getEntityReviewMock.mockResolvedValue([
      { synopsis: 'NA', comment: 'NA', review_id: 2, entity_id: 1848 },
    ]);
    const data = useEntityInfo();
    await data.loadReview(1848);

    expect(data.review_info.value.comment).toBe('');
    expect(data.review_info.value.synopsis).toBe('');
  });

  it('reset aborts and invalidates entity and review successes that settle afterwards', async () => {
    const entity = deferred<{ data: Array<{ entity_id: number; symbol: string }> }>();
    const review = deferred<Array<Record<string, unknown>>>();
    listEntitiesMock.mockReturnValue(entity.promise);
    getEntityReviewMock.mockReturnValue(review.promise);
    const data = useEntityInfo();

    const entityRequest = data.loadEntity(1);
    const reviewRequest = data.loadReview(1);
    data.reset();

    entity.resolve({ data: [{ entity_id: 1, symbol: 'STALE' }] });
    review.resolve([{ synopsis: 'stale', comment: '', review_id: 1, entity_id: 1 }]);
    await Promise.all([entityRequest, reviewRequest]);

    expect(data.entity_info.value).toEqual({});
    expect(data.reviewLoadedData.value).toBeNull();
    expect(data.review_info.value.synopsis).toBeUndefined();
  });

  it('a load that fails after a reset stays silent', async () => {
    const review = deferred<unknown>();
    getEntityReviewMock.mockReturnValue(review.promise);
    const data = useEntityInfo();

    const reviewRequest = data.loadReview(1);
    data.reset();
    review.reject(new Error('stale failure'));

    await expect(reviewRequest).resolves.toBeUndefined();
    expect(data.reviewLoadedData.value).toBeNull();
  });

  it('rejects when the current review cannot be loaded', async () => {
    getEntityReviewMock.mockRejectedValueOnce(new Error('offline')).mockResolvedValueOnce([]);
    const data = useEntityInfo();

    await expect(data.loadReview(1)).rejects.toThrow('offline');
    await expect(data.loadReview(1)).rejects.toThrow('No review found for entity 1');
  });

  it('passes the review subresource abort signal as the typed client config', async () => {
    getEntityReviewMock.mockResolvedValue([{ synopsis: '', comment: '', review_id: 1, entity_id: 1 }]);
    const data = useEntityInfo();

    await data.loadReview(1);

    const config = expect.objectContaining({ signal: expect.any(AbortSignal) });
    expect(getEntityPhenotypesMock).toHaveBeenCalledWith(1, {}, config);
    expect(getEntityVariationMock).toHaveBeenCalledWith(1, {}, config);
    expect(getEntityPublicationsMock).toHaveBeenCalledWith(1, {}, config);
  });
});
