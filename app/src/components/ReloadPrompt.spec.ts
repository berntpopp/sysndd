import { mount } from '@vue/test-utils';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { nextTick, ref } from 'vue';
import { createRouter, createWebHistory } from 'vue-router';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import ReloadPrompt from './ReloadPrompt.vue';

const registerServiceWorker = vi.fn();
const checkForUpdate = vi.fn();
const stop = vi.fn();
const updateServiceWorker = vi.fn();
const needRefresh = ref(false);
const offlineReady = ref(false);

let registerOptions:
  | {
      onNeedRefresh?: () => void;
      onNeedReload?: () => void;
      onRegisteredSW?: (swUrl: string, registration: ServiceWorkerRegistration | undefined) => void;
    }
  | undefined;

vi.mock('@/composables/usePwaUpdateChecks', () => ({
  usePwaUpdateChecks: () => ({
    registerServiceWorker,
    checkForUpdate,
    stop,
  }),
}));

vi.mock('virtual:pwa-register/vue', () => ({
  useRegisterSW: vi.fn((options) => {
    registerOptions = options;
    return {
      needRefresh,
      offlineReady,
      updateServiceWorker,
    };
  }),
}));

const chunkLoadFailure = ref<{ target: string } | null>(null);
const reloadAfterChunkFailure = vi.fn();
const dismissChunkFailure = vi.fn();
vi.mock('@/pwa/chunkRecovery', () => ({
  get chunkLoadFailure() {
    return chunkLoadFailure;
  },
  reloadAfterChunkFailure: () => reloadAfterChunkFailure(),
  dismissChunkFailure: () => dismissChunkFailure(),
}));

async function mountPrompt() {
  const router = createRouter({
    history: createWebHistory(),
    routes: [
      { path: '/', component: { template: '<div />' } },
      { path: '/Genes/:symbol', component: { template: '<div />' } },
    ],
  });

  await router.push('/');
  await router.isReady();

  const wrapper = mount(ReloadPrompt, {
    global: {
      plugins: [router],
    },
  });

  return { router, wrapper };
}

describe('ReloadPrompt', () => {
  beforeEach(() => {
    registerServiceWorker.mockReset();
    checkForUpdate.mockReset();
    stop.mockReset();
    updateServiceWorker.mockReset();
    needRefresh.value = false;
    chunkLoadFailure.value = null;
    reloadAfterChunkFailure.mockReset();
    offlineReady.value = false;
    registerOptions = undefined;
  });

  it('registers dense update checks when the service worker is registered', async () => {
    await mountPrompt();
    const registration = { update: vi.fn() } as unknown as ServiceWorkerRegistration;

    registerOptions?.onRegisteredSW?.('/sw.js', registration);

    expect(registerServiceWorker).toHaveBeenCalledWith('/sw.js', registration);
  });

  it('checks for updates on route changes after registration', async () => {
    const { router } = await mountPrompt();
    registerOptions?.onRegisteredSW?.('/sw.js', {
      update: vi.fn(),
    } as unknown as ServiceWorkerRegistration);

    await router.push('/Genes/ARID1B');

    expect(checkForUpdate).toHaveBeenCalledWith('route');
  });

  it('renders an accessible compact update prompt', async () => {
    needRefresh.value = true;
    const { wrapper } = await mountPrompt();

    expect(wrapper.get('[role="status"]').text()).toContain('New SysNDD version available');
    expect(wrapper.get('button.btn-primary').text()).toBe('Update');
  });

  it('offers a reload when part of the app could not be loaded', async () => {
    chunkLoadFailure.value = { target: '/Genes' };
    const { wrapper } = await mountPrompt();

    expect(wrapper.findAll('.reload-prompt')).toHaveLength(1);
    expect(wrapper.get('[role="alert"]').text()).toContain('Save your work');
    await wrapper.get('button.btn-primary').trigger('click');
    expect(reloadAfterChunkFailure).toHaveBeenCalledOnce();
    await wrapper.get('button.btn-link').trigger('click');
    expect(dismissChunkFailure).toHaveBeenCalledOnce();
  });

  it('activates a waiting service worker before it opens the missing page', async () => {
    const { wrapper } = await mountPrompt();
    registerOptions?.onNeedRefresh?.();
    needRefresh.value = true;
    await nextTick();
    await wrapper.get('button.reload-prompt__dismiss').trigger('click');
    chunkLoadFailure.value = { target: '/ManageUser' };
    await nextTick();

    expect(wrapper.findAll('.reload-prompt')).toHaveLength(1);
    await wrapper.get('button.btn-primary').trigger('click');
    expect(updateServiceWorker).toHaveBeenCalledWith(true);
    expect(reloadAfterChunkFailure).not.toHaveBeenCalled();

    registerOptions?.onNeedReload?.();
    expect(reloadAfterChunkFailure).toHaveBeenCalledOnce();
  });

  it('offsets the fixed prompt above the fixed footer', () => {
    const source = readFileSync(fileURLToPath(import.meta.url).replace(/\.spec\.ts$/, '.vue'), {
      encoding: 'utf8',
    });

    expect(source).toContain('--app-footer-height');
    expect(source).toMatch(/bottom:\s*calc\(var\(--app-footer-height,\s*48px\)\s*\+\s*1rem/);
  });
});
