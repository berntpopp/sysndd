import { describe, expect, it, vi } from 'vitest';
import { useEditSession } from '@/views/curate/composables/useEditSession';
import Review from './Review.vue';

interface ModalItem {
  entity_id: number;
  review_id: number;
  status_id: number;
  re_review_review_saved: number;
  re_review_status_saved: number;
}

interface ModalContext {
  reviewEdit: ReturnType<typeof useEditSession>;
  statusEdit: ReturnType<typeof useEditSession>;
  openEditor: unknown;
  reviewModals: {
    setReviewTarget: (item: ModalItem) => void;
    setStatusTarget: (item: ModalItem) => void;
  };
  reviewData: {
    resetEntityContext: () => void;
    getEntity: (entityId: number) => Promise<void>;
    loadReviewInfo: (reviewId: number, saved: number) => Promise<void>;
  };
  reviewForm: {
    loadReviewData: (reviewId: number, saved: number) => Promise<void>;
    /** #608: entity-scoped variation provenance load, awaited by infoReview. */
    loadVariationProvenance: (entityId: number) => Promise<void>;
  };
  statusForm: {
    loadStatusData: (statusId: number, saved: number) => Promise<void>;
  };
  $refs: { reviewModalRef: { show: () => void }; statusModalRef: { show: () => void } };
}

interface ReviewMethods {
  infoReview: (this: ModalContext, item: ModalItem) => Promise<void>;
  infoStatus: (this: ModalContext, item: ModalItem) => Promise<void>;
  openEditor: unknown;
  saveEditor: unknown;
}

const methods = (Review as unknown as { methods: ReviewMethods }).methods;

function deferred<T>() {
  let resolve!: (value: T) => void;
  const promise = new Promise<T>((done) => {
    resolve = done;
  });
  return { promise, resolve };
}

function item(entityId: number): ModalItem {
  return {
    entity_id: entityId,
    review_id: entityId + 100,
    status_id: entityId + 200,
    re_review_review_saved: 0,
    re_review_status_saved: 0,
  };
}

function context(getEntity: ModalContext['reviewData']['getEntity']): ModalContext {
  return {
    reviewEdit: useEditSession(),
    statusEdit: useEditSession(),
    openEditor: methods.openEditor,
    reviewModals: { setReviewTarget: vi.fn(), setStatusTarget: vi.fn() },
    reviewData: {
      resetEntityContext: vi.fn(),
      getEntity,
      loadReviewInfo: vi.fn().mockResolvedValue(undefined),
    },
    reviewForm: {
      loadReviewData: vi.fn().mockResolvedValue(undefined),
      loadVariationProvenance: vi.fn().mockResolvedValue(undefined),
    },
    statusForm: { loadStatusData: vi.fn().mockResolvedValue(undefined) },
    $refs: {
      reviewModalRef: { show: vi.fn() },
      statusModalRef: { show: vi.fn() },
    },
  };
}

describe('Review.vue modal request ownership', () => {
  it('rapid A→B review opens do not load A data into B modal', async () => {
    const first = deferred<void>();
    const vm = context(vi.fn().mockReturnValueOnce(first.promise).mockResolvedValueOnce(undefined));

    const openA = methods.infoReview.call(vm, item(1));
    const openB = methods.infoReview.call(vm, item(2));
    await openB;
    first.resolve();
    await openA;

    expect(vm.reviewForm.loadReviewData).toHaveBeenCalledOnce();
    expect(vm.reviewForm.loadReviewData).toHaveBeenCalledWith(102, 0);
    expect(vm.$refs.reviewModalRef.show).toHaveBeenCalledOnce();
  });

  it('rapid A→B status opens do not load A data into B modal', async () => {
    const first = deferred<void>();
    const vm = context(vi.fn().mockReturnValueOnce(first.promise).mockResolvedValueOnce(undefined));

    const openA = methods.infoStatus.call(vm, item(1));
    const openB = methods.infoStatus.call(vm, item(2));
    await openB;
    first.resolve();
    await openA;

    expect(vm.statusForm.loadStatusData).toHaveBeenCalledOnce();
    expect(vm.statusForm.loadStatusData).toHaveBeenCalledWith(202, 0);
    expect(vm.$refs.statusModalRef.show).toHaveBeenCalledOnce();
  });

  it('allows form loaders to own A→B review data after both child loads start', async () => {
    const firstLoad = deferred<void>();
    const secondLoad = deferred<void>();
    const vm = context(vi.fn().mockResolvedValue(undefined));
    vm.reviewForm.loadReviewData = vi
      .fn()
      .mockReturnValueOnce(firstLoad.promise)
      .mockReturnValueOnce(secondLoad.promise);

    const openA = methods.infoReview.call(vm, item(1));
    await Promise.resolve();
    const openB = methods.infoReview.call(vm, item(2));
    await Promise.resolve();
    expect(vm.reviewForm.loadReviewData).toHaveBeenCalledTimes(2);

    secondLoad.resolve();
    await openB;
    firstLoad.resolve();
    await openA;

    expect(vm.reviewData.loadReviewInfo).toHaveBeenCalledTimes(1);
    expect(vm.reviewData.loadReviewInfo).toHaveBeenCalledWith(102, 0);
    expect(vm.$refs.reviewModalRef.show).toHaveBeenCalledOnce();
  });

  it('allows form loaders to own A→B status data after both child loads start', async () => {
    const firstLoad = deferred<void>();
    const secondLoad = deferred<void>();
    const vm = context(vi.fn().mockResolvedValue(undefined));
    vm.statusForm.loadStatusData = vi
      .fn()
      .mockReturnValueOnce(firstLoad.promise)
      .mockReturnValueOnce(secondLoad.promise);

    const openA = methods.infoStatus.call(vm, item(1));
    await Promise.resolve();
    const openB = methods.infoStatus.call(vm, item(2));
    await Promise.resolve();
    expect(vm.statusForm.loadStatusData).toHaveBeenCalledTimes(2);

    secondLoad.resolve();
    await openB;
    firstLoad.resolve();
    await openA;

    expect(vm.$refs.statusModalRef.show).toHaveBeenCalledOnce();
  });
});

describe('Review.vue edit-modal submit (B13)', () => {
  type SubmitCtx = Record<string, unknown> & {
    $refs: { reviewModalRef: { hide: () => void }; statusModalRef: { hide: () => void } };
  };
  const submit = methods as unknown as Record<
    'submitReviewChange' | 'submitStatusChange',
    (this: SubmitCtx) => Promise<void>
  >;

  async function submitCtx(submitForm: () => Promise<unknown>): Promise<SubmitCtx> {
    const reviewEdit = useEditSession();
    const statusEdit = useEditSession();
    const row = { re_review_entity_id: 7 };
    await reviewEdit.open(row, async () => undefined);
    await statusEdit.open(row, async () => undefined);
    const form = { submitForm, resetForm: vi.fn(), reviewId: { value: 1 } };
    return {
      reviewEdit,
      statusEdit,
      saveEditor: methods.saveEditor,
      reviewData: { updateRow: vi.fn() },
      reviewForm: form,
      statusForm: form,
      statusFormData: { status_id: 1 },
      makeToast: vi.fn(),
      announce: vi.fn(),
      loadReReviewData: vi.fn().mockResolvedValue(undefined),
      $refs: { reviewModalRef: { hide: vi.fn() }, statusModalRef: { hide: vi.fn() } },
    };
  }

  it.each([
    ['submitReviewChange', 'reviewModalRef'],
    ['submitStatusChange', 'statusModalRef'],
  ] as const)('%s keeps the modal open on failure and hides it on success', async (fn, ref) => {
    const failed = await submitCtx(vi.fn().mockRejectedValue(new Error('500')));
    await submit[fn].call(failed);
    expect(failed.$refs[ref].hide).not.toHaveBeenCalled();

    const saved = await submitCtx(vi.fn().mockResolvedValue(null));
    await submit[fn].call(saved);
    expect(saved.$refs[ref].hide).toHaveBeenCalledOnce();
  });

  it('ignores a second click while the first save is in flight', async () => {
    const pending = deferred<null>();
    const submitForm = vi.fn().mockReturnValue(pending.promise);
    const vm = await submitCtx(submitForm);
    const first = submit.submitReviewChange.call(vm);
    await submit.submitReviewChange.call(vm);
    pending.resolve(null);
    await first;
    expect(submitForm).toHaveBeenCalledOnce();
  });
});
