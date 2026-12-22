import { mount } from '@vue/test-utils';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import { defineComponent, h, nextTick, ref } from 'vue';
import { PLDDT_LEGEND } from '@/types/alphafold';

interface Added {
  type: string;
  params: Record<string, unknown>;
}

const ngl = vi.hoisted(() => ({
  stages: [] as Array<Record<string, unknown>>,
  schemes: [] as Array<(this: Record<string, unknown>) => void>,
}));

vi.mock('ngl', () => {
  class Stage {
    pending: Array<(component: unknown) => void> = [];
    disposed = false;
    viewerControls = { getOrientation: () => ({}), orient: vi.fn() };
    viewer: { renderer: { forceContextLoss: ReturnType<typeof vi.fn> }; wrapper: HTMLElement };
    removeAllComponents = vi.fn();
    handleResize = vi.fn();
    constructor(container: HTMLElement) {
      const wrapper = document.createElement('div');
      container.appendChild(wrapper);
      this.viewer = { renderer: { forceContextLoss: vi.fn() }, wrapper };
      ngl.stages.push(this as unknown as Record<string, unknown>);
    }
    loadFile() {
      return new Promise((resolve) => this.pending.push(resolve));
    }
    dispose() {
      this.disposed = true;
    }
  }
  return {
    Stage,
    ColormakerRegistry: {
      addScheme: (definition: (this: Record<string, unknown>) => void) => {
        ngl.schemes.push(definition);
        return 'plddt-scheme';
      },
    },
  };
});

import { use3DStructure } from './use3DStructure';
import { plddtColor } from './plddtColorScheme';

function component(added: Added[], atomCount = 100) {
  return {
    structure: { atomCount },
    addRepresentation: (type: string, params: Record<string, unknown>) => {
      added.push({ type, params });
      const representation = { visible: params.visible !== false, build: () => {} };
      drawn[type] = representation;
      return {
        setVisibility: (visible: boolean) => (representation.visible = visible),
        repr: { tasks: { onZeroOnce: (done: () => void) => (representation.build = done) } },
      };
    },
    autoView: vi.fn(),
  };
}

/** Representations of the newest structure; `build()` stands for NGL finishing one. */
const drawn: Record<string, { visible: boolean; build: () => void }> = {};
const visibleTypes = () => Object.keys(drawn).filter((type) => drawn[type].visible);

async function setup() {
  let api!: ReturnType<typeof use3DStructure>;
  const wrapper = mount(
    defineComponent({
      setup() {
        const container = ref<HTMLElement | null>(null);
        api = use3DStructure(container);
        return () => h('div', { ref: container });
      },
    }),
    { attachTo: document.body }
  );
  await nextTick(); // the Stage is created once the container ref is set
  const stage = ngl.stages.at(-1) as unknown as {
    pending: Array<(c: unknown) => void>;
    disposed: boolean;
    viewer: { renderer: { forceContextLoss: ReturnType<typeof vi.fn> }; wrapper: HTMLElement };
  };
  return { api, wrapper, stage };
}

describe('use3DStructure', () => {
  beforeEach(() => {
    vi.stubGlobal(
      'ResizeObserver',
      class {
        observe() {}
        disconnect() {}
      }
    );
  });

  it('paints every representation with the legend bands and defers the hidden ones', async () => {
    const { api, stage } = await setup();
    const added: Added[] = [];
    const loading = api.loadStructure('/a.pdb');
    stage.pending[0](component(added));
    await loading;

    expect(added.map((a) => a.type)).toEqual(['cartoon', 'surface', 'ball+stick']);
    expect(added.map((a) => a.params.colorScheme)).toEqual(Array(3).fill('plddt-scheme'));
    expect(added.map((a) => a.params.lazy)).toEqual([undefined, true, true]);

    const maker: { atomColor?: (atom: { bfactor: number }) => number } = {};
    ngl.schemes[0].call(maker as Record<string, unknown>);
    expect(maker.atomColor!({ bfactor: 97 })).toBe(0x0053d6);
    expect(maker.atomColor!({ bfactor: 30 })).toBe(0xff7d45);
  });

  it('keeps the current view until the chosen one is built', async () => {
    const { api, stage } = await setup();
    const loading = api.loadStructure('/a.pdb');
    stage.pending[0](component([]));
    await loading;

    api.setRepresentation('surface');
    expect(api.activeRepresentation.value).toBe('surface');
    expect(api.isBuilding.value).toBe(true);
    expect(visibleTypes()).toContain('cartoon');

    drawn.surface.build();
    expect(api.isBuilding.value).toBe(false);
    expect(visibleTypes()).toEqual(['surface']);
  });

  it('shows only the last choice when an earlier view is built later', async () => {
    const { api, stage } = await setup();
    const loading = api.loadStructure('/a.pdb');
    stage.pending[0](component([]));
    await loading;

    api.setRepresentation('surface');
    api.setRepresentation('ball+stick');
    drawn['ball+stick'].build();
    drawn.surface.build();
    expect(visibleTypes()).toEqual(['ball+stick']);
    expect(api.isBuilding.value).toBe(false);
  });

  it('ignores a load that finishes after a newer one', async () => {
    const { api, stage } = await setup();
    const first: Added[] = [];
    const second: Added[] = [];
    const a = api.loadStructure('/a.pdb');
    const b = api.loadStructure('/b.pdb');
    stage.pending[1](component(second));
    await b;
    stage.pending[0](component(first));
    await a;
    expect(second).toHaveLength(3);
    expect(first).toHaveLength(0);
    expect(api.isLoading.value).toBe(false);
  });

  it('reports a file without atoms as a failed load', async () => {
    vi.spyOn(console, 'error').mockImplementation(() => {});
    const added: Added[] = [];
    const { api, stage, wrapper } = await setup();
    const done = api.loadStructure('/not-found.pdb');
    stage.pending[0](component(added, 0));
    await expect(done).rejects.toThrow();
    expect(api.error.value).toContain('Failed to load 3D structure');
    expect(added).toEqual([]);
    wrapper.unmount();
  });

  it('releases the WebGL context on unmount and drops a load still in flight', async () => {
    const { api, wrapper, stage } = await setup();
    const added: Added[] = [];
    const loading = api.loadStructure('/a.pdb');
    wrapper.unmount();
    stage.pending[0](component(added));
    await loading;

    expect(stage.disposed).toBe(true);
    expect(stage.viewer.renderer.forceContextLoss).toHaveBeenCalledOnce();
    expect(stage.viewer.wrapper.isConnected).toBe(false);
    expect(added).toHaveLength(0);
  });
});

describe('plddtColor', () => {
  const [veryHigh, confident, low, veryLow] = PLDDT_LEGEND.map((band) => band.color);

  it.each([
    [97, veryHigh],
    [90, confident],
    [70, confident],
    [69.9, low],
    [50, low],
    [49.9, veryLow],
    [0, veryLow],
  ])('colours pLDDT %s as the legend does', (score, color) => {
    expect(plddtColor(score)).toBe(color);
  });
});
