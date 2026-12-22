// vitest.setup.ts
// Global test setup - runs before each test file

/// <reference types="vitest-axe/extend-expect" />

import { Blob as NodeBlob } from 'node:buffer';
import { vi, beforeEach, afterEach, beforeAll, afterAll, expect } from 'vitest';
import * as matchers from 'vitest-axe/matchers';
import axios from 'axios';
import { config } from '@vue/test-utils';
import { createHead } from '@unhead/vue/client';

// =============================================================================
// Accessibility Testing Matchers (vitest-axe)
// =============================================================================

// Extend Vitest expect with accessibility matchers (toHaveNoViolations)
expect.extend(matchers);

// =============================================================================
// Global head (@unhead/vue) for useHead() in isolated component mounts
// =============================================================================
// Views call useHead() in setup() to set the per-route document <title>.
// Without a provided head, injectHead() throws "useHead() was called without
// provide context". Install a shared head plugin into every VTU mount via the
// global config so isolated view specs don't need to wire it themselves. The
// head's accumulated state is irrelevant to assertions.
config.global.plugins = [...(config.global.plugins ?? []), createHead()];

// Axios 1.16 + MSW 2.14+ can fail under Vitest/jsdom when the XHR adapter
// synthesizes binary responses (`responseType: "blob"`). The fetch adapter
// preserves the same request surface while letting MSW return Blob bodies.
function configureAxiosForTests() {
  axios.defaults.adapter = 'fetch';
  axios.defaults.baseURL = window.location.origin;
}

configureAxiosForTests();

// =============================================================================
// Browser API Mocks (required for Bootstrap and Vue components)
// =============================================================================

// Keep Blob identity aligned with the Node fetch stack used by Axios/MSW.
Object.defineProperty(globalThis, 'Blob', { value: NodeBlob });
Object.defineProperty(window, 'Blob', { value: NodeBlob });

// Mock window.matchMedia (required for Bootstrap components)
Object.defineProperty(window, 'matchMedia', {
  writable: true,
  value: vi.fn().mockImplementation((query: string) => ({
    matches: false,
    media: query,
    onchange: null,
    addListener: vi.fn(),
    removeListener: vi.fn(),
    addEventListener: vi.fn(),
    removeEventListener: vi.fn(),
    dispatchEvent: vi.fn(),
  })),
});

// Mock localStorage
const localStorageMock = (() => {
  let store: Record<string, string> = {};
  return {
    getItem: vi.fn((key: string) => store[key] || null),
    setItem: vi.fn((key: string, value: string) => {
      store[key] = value;
    }),
    removeItem: vi.fn((key: string) => {
      delete store[key];
    }),
    clear: vi.fn(() => {
      store = {};
    }),
    key: (index: number) => Object.keys(store)[index] ?? null,
    get length() {
      return Object.keys(store).length;
    },
  };
})();
Object.defineProperty(window, 'localStorage', { value: localStorageMock });

// =============================================================================
// MSW Server Setup (network-level API mocking)
// =============================================================================

import { server } from './src/test-utils/mocks/server';

// Start MSW server before all tests.
// Phase B.B1: `onUnhandledFrame: 'error'` — any spec that reaches an
// un-mocked API path fails loudly instead of silently hitting the real
// network. If a new spec needs a handler that isn't in
// src/test-utils/mocks/handlers.ts, add it there first (with a 2xx + 4xx
// branch and an OpenAPI path comment); do not weaken this back to 'warn'.
beforeAll(() => {
  server.listen({ onUnhandledFrame: 'error' });
});

// =============================================================================
// Per-test Cleanup
// =============================================================================

// Reset mocks and MSW handlers between tests
beforeEach(() => {
  configureAxiosForTests();
  localStorageMock.clear();
  vi.clearAllMocks();
});

afterEach(() => {
  vi.restoreAllMocks();
  // Reset MSW handlers to defaults after each test
  server.resetHandlers();
});

// =============================================================================
// Global Cleanup
// =============================================================================

// Close MSW server after all tests
afterAll(() => {
  server.close();
});
