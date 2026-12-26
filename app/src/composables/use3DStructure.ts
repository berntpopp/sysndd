// composables/use3DStructure.ts

/**
 * Composable for NGL Viewer lifecycle management
 *
 * Provides a Vue 3 composable that handles NGL Stage initialization,
 * AlphaFold structure loading, representation toggling, variant marker management,
 * and proper cleanup to prevent WebGL context leaks.
 *
 * CRITICAL: NGL Stage instance is stored in a non-reactive variable (let stage)
 * to avoid Vue reactivity triggering performance issues with WebGL objects.
 * All NGL representations are wrapped in markRaw() before storage.
 *
 * CRITICAL: onBeforeUnmount disposes the Stage AND releases its WebGL context.
 * Browsers allow 8-16 live contexts per page, and stage.dispose() alone leaves the
 * context alive until garbage collection.
 *
 * Pattern: Follows useCytoscape.ts non-reactive pattern for WebGL library integration.
 *
 * @returns NGL control functions and state
 */

import { ref, watch, onBeforeUnmount, markRaw, readonly, type Ref } from 'vue';
import * as NGL from 'ngl';
import type { RepresentationType } from '@/types/alphafold';
import { getPlddtColorScheme } from './plddtColorScheme';

/**
 * State and controls returned by the composable
 */
export interface Use3DStructureReturn {
  /** Whether the NGL Stage is initialized */
  isInitialized: Readonly<Ref<boolean>>;
  /** Whether a structure is currently loading */
  isLoading: Readonly<Ref<boolean>>;
  /** Error message if operation failed, null otherwise */
  error: Readonly<Ref<string | null>>;
  /** Active representation type (cartoon/surface/ball+stick) */
  activeRepresentation: Readonly<Ref<RepresentationType>>;
  /** The active representation is still being built; the previous one stays visible */
  isBuilding: Readonly<Ref<boolean>>;
  /** Load AlphaFold structure from URL (PDB or CIF format) */
  loadStructure: (url: string) => Promise<void>;
  /** Add variant marker at residue position (ACMG-colored sphere) */
  addVariantMarker: (residue: number, color: string, label: string) => void;
  /** Remove variant marker at residue position */
  removeVariantMarker: (residue: number) => void;
  /** Remove all variant markers */
  clearAllVariantMarkers: () => void;
  /** Switch between cartoon/surface/ball+stick representations */
  setRepresentation: (type: RepresentationType) => void;
  /** Reset view to default orientation (auto-center and zoom) */
  resetView: () => void;
  /** Export current view as PNG data URL (2x resolution) */
  exportPNG: () => Promise<string | null>;
  /** Get residue numbers of currently displayed variant markers */
  getVariantMarkerResidues: () => number[];
  /** Cleanup Stage and release WebGL context */
  cleanup: () => void;
}

/**
 * Composable for managing NGL Stage lifecycle
 *
 * @param containerRef - Ref to the container HTML element
 * @returns State and control functions for the NGL Stage instance
 *
 * @example
 * ```typescript
 * const viewerContainer = ref<HTMLElement | null>(null);
 *
 * const {
 *   isInitialized,
 *   loadStructure,
 *   addVariantMarker,
 *   setRepresentation,
 * } = use3DStructure(viewerContainer);
 *
 * watch(metadata, (newMeta) => {
 *   if (newMeta?.pdb_url) {
 *     loadStructure(newMeta.pdb_url);
 *   }
 * });
 * ```
 */
export function use3DStructure(containerRef: Ref<HTMLElement | null>): Use3DStructureReturn {
  // CRITICAL: Store NGL instances in non-reactive variables
  // Using ref() would cause Vue reactivity to trigger performance issues
  // with WebGL objects (frozen UI, 100+ layout recalculations)
  // NGL v2.4.0 TypeScript typings are incomplete, so use any for Component
  let stage: InstanceType<typeof NGL.Stage> | null = null;
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  let structureComponent: any = null; // NGL.Component (untyped in v2.4.0)

  // Store initial camera orientation for resetView (4x4 transformation matrix)
  // Captured after autoView() in loadStructure() so reset returns to default view
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  let initialOrientation: any = null;

  // Representation references for visibility toggle (Map is non-reactive)
  // Each NGL representation is wrapped in markRaw before storage
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  const representations = new Map<string, any>();

  // Reactive state for UI binding (only UI-facing state is reactive)
  const isInitialized = ref(false);
  const isLoading = ref(false);
  const error = ref<string | null>(null);
  const activeRepresentation = ref<RepresentationType>('cartoon');
  const isBuilding = ref(false);

  // Identifies the newest load. A load that finishes after a newer one started, or
  // after cleanup, no longer owns the viewer and must not touch it.
  let loadId = 0;

  // ResizeObserver for detecting when container gets valid dimensions
  let resizeObserver: ResizeObserver | null = null;

  /**
   * Handle window resize - updates Stage viewport
   */
  function handleResize(): void {
    if (stage) {
      stage.handleResize();
    }
  }

  /**
   * Dispose the Stage and give its WebGL context back to the browser.
   *
   * NGL's own dispose() neither frees component buffers nor loses the context, so
   * without the last two steps Chromium starts killing contexts after ~16 gene pages.
   */
  function disposeStage(): void {
    if (!stage) return;
    const { renderer, wrapper } = stage.viewer;
    stage.removeAllComponents();
    stage.dispose();
    renderer.forceContextLoss();
    wrapper.remove();
    stage = null;
  }

  /**
   * Initialize NGL Stage (private, called from container watch)
   */
  function initStage(): void {
    if (!containerRef.value) {
      console.warn('use3DStructure: container element not available');
      return;
    }

    disposeStage();

    stage = new NGL.Stage(containerRef.value, {
      backgroundColor: 'white',
      tooltip: false, // Disable NGL's built-in tooltip (has broken dimensions)
    });

    // Handle window resize
    window.addEventListener('resize', handleResize);

    // CRITICAL: In flexbox layouts and Vue's lazy tab rendering, the container
    // may not have final dimensions at Stage creation time. Use ResizeObserver
    // to detect when the container actually has valid dimensions.
    // This is more reliable than arbitrary timeouts.
    // See: https://github.com/nglviewer/ngl/issues/890
    resizeObserver = new ResizeObserver((entries) => {
      for (const entry of entries) {
        const { width, height } = entry.contentRect;
        // Only trigger resize when container has actual dimensions
        if (width > 0 && height > 0 && stage) {
          stage.handleResize();
        }
      }
    });
    resizeObserver.observe(containerRef.value);

    // Also use rAF + timeout as fallback for initial render
    requestAnimationFrame(() => {
      if (stage) {
        stage.handleResize();
      }
      // Longer timeout (300ms) for Bootstrap Vue lazy tab transitions
      setTimeout(() => {
        if (stage) {
          stage.handleResize();
        }
      }, 300);
    });

    isInitialized.value = true;
  }

  /**
   * Load AlphaFold structure from URL (PDB or CIF format)
   *
   * NGL auto-detects file format from URL extension.
   * Default: cartoon with pLDDT confidence coloring.
   * Surface and ball+stick are registered hidden; their geometry is built when the
   * user first shows them.
   *
   * @param url - URL to structure file (PDB or CIF format)
   */
  async function loadStructure(url: string): Promise<void> {
    if (!stage) {
      error.value = 'Viewer not initialized';
      return;
    }

    const currentLoad = ++loadId;
    isLoading.value = true;
    error.value = null;

    try {
      // Remove previous structure
      if (structureComponent) {
        stage.removeAllComponents();
        representations.clear();
        structureComponent = null;
      }

      // Load structure file (NGL auto-detects PDB/CIF from URL extension)
      const component = await stage.loadFile(url);
      if (currentLoad !== loadId || !stage) return;
      structureComponent = component;
      // NGL reads any text as a PDB file: an error page becomes a structure without atoms.
      if (!structureComponent?.structure?.atomCount) throw new Error('No atoms in the file');

      // AlphaFold stores pLDDT in the b-factor column; every representation uses
      // the same absolute bands as the legend (STRUCT3D-01, STRUCT3D-02).
      const colorScheme = getPlddtColorScheme();
      const cartoonRepr = structureComponent.addRepresentation('cartoon', { colorScheme });
      representations.set('cartoon', markRaw(cartoonRepr));

      // `lazy` defers the geometry until the representation is shown. Building the
      // hidden surface up front blocks the main thread for seconds on long proteins.
      for (const type of ['surface', 'ball+stick'] as const) {
        const repr = structureComponent.addRepresentation(type, {
          colorScheme,
          visible: false,
          lazy: true,
        });
        representations.set(type, markRaw(repr));
      }

      activeRepresentation.value = 'cartoon';
      isBuilding.value = false;

      // Auto-center and zoom to fit structure (STRUCT3D-05 default view)
      structureComponent.autoView();

      // Save initial camera orientation for resetView() (STRUCT3D-06)
      // Uses NGL ViewerControls to capture 4x4 transformation matrix
      // This is restored in resetView() to return to exact default orientation
      initialOrientation = stage.viewerControls.getOrientation();

      // Force resize after structure load to ensure canvas fills container
      // This handles cases where container dimensions changed during load
      stage.handleResize();
    } catch (err) {
      if (currentLoad !== loadId) return;
      console.error('use3DStructure: Failed to load structure:', err);
      error.value = 'Failed to load 3D structure. Please try again.';
      throw err;
    } finally {
      if (currentLoad === loadId) isLoading.value = false;
    }
  }

  /**
   * Switch between cartoon/surface/ball+stick representations (STRUCT3D-02)
   *
   * A lazy representation is built on first use and reused afterwards. The surface of a
   * long protein takes many seconds, so the previous view stays until the new one is there.
   *
   * @param type - Representation type to activate
   */
  function setRepresentation(type: RepresentationType): void {
    if (!structureComponent) return;

    const shown = representations.get(type);
    if (!shown) return;

    activeRepresentation.value = type;
    isBuilding.value = true;
    shown.setVisibility(true);
    shown.repr.tasks.onZeroOnce(() => {
      // Another view was chosen, or the structure replaced, while this one was built
      if (activeRepresentation.value !== type || representations.get(type) !== shown) return;
      isBuilding.value = false;
      for (const name of ['cartoon', 'surface', 'ball+stick'] as const) {
        if (name !== type) representations.get(name)?.setVisibility(false);
      }
    });
  }

  /**
   * Add variant marker at residue position (STRUCT3D-03)
   *
   * Creates an ACMG-colored spacefill representation (enlarged sphere) at the residue position.
   * If a marker already exists at this position, it is removed first (toggle behavior).
   *
   * @param residue - Residue number (1-indexed)
   * @param color - Hex color (e.g., ACMG_COLORS.pathogenic)
   * @param label - Variant label for identification (e.g., "p.Arg123Trp")
   */
  function addVariantMarker(residue: number, color: string, label: string): void {
    if (!structureComponent) return;

    const key = `variant-${residue}`;

    // Remove existing marker for this residue (toggle off/on)
    if (representations.has(key)) {
      removeVariantMarker(residue);
    }

    // Add spacefill representation at residue position (ACMG-colored sphere)
    const variantRepr = structureComponent.addRepresentation('spacefill', {
      sele: `${residue}`, // NGL residue selection language
      color: color, // ACMG hex color from ACMG_COLORS
      radius: 2.0, // Enlarged sphere for visibility
      name: label, // Variant label for identification
    });

    representations.set(key, markRaw(variantRepr));
  }

  /**
   * Remove variant marker at residue position
   *
   * @param residue - Residue number (1-indexed)
   */
  function removeVariantMarker(residue: number): void {
    const key = `variant-${residue}`;
    const repr = representations.get(key);
    if (repr && structureComponent) {
      structureComponent.removeRepresentation(repr);
      representations.delete(key);
    }
  }

  /**
   * Remove all variant markers
   */
  function clearAllVariantMarkers(): void {
    if (!structureComponent) return;

    // Remove all variant-* representations
    for (const [key, repr] of representations.entries()) {
      if (key.startsWith('variant-')) {
        structureComponent.removeRepresentation(repr);
        representations.delete(key);
      }
    }
  }

  /**
   * Reset view to default orientation (STRUCT3D-06)
   *
   * Restores the camera to the exact orientation captured after initial load,
   * then auto-centers and zooms to fit the entire structure.
   * This ensures rotation is reset, not just zoom/pan.
   */
  function resetView(): void {
    if (!stage || !structureComponent) return;

    // Restore saved initial orientation (includes rotation, zoom, pan)
    // This is the orientation captured after autoView() in loadStructure()
    if (initialOrientation) {
      stage.viewerControls.orient(initialOrientation);
    } else {
      // Fallback: just auto-center if no initial orientation saved
      structureComponent.autoView();
    }
  }

  /**
   * Export current view as PNG (2x resolution for high quality)
   *
   * Uses NGL's built-in stage.makeImage() method to capture the current view.
   * Returns a data URL that can be used for download.
   *
   * @returns Data URL of the PNG image, or null if export fails
   */
  async function exportPNG(): Promise<string | null> {
    if (!stage) return null;

    try {
      // NGL Stage has makeImage() method that returns a Blob
      const blob = await stage.makeImage({
        factor: 2, // 2x resolution for high quality
        antialias: true,
        trim: false,
        transparent: false,
      });

      // Convert Blob to data URL
      return new Promise((resolve) => {
        const reader = new FileReader();
        reader.onloadend = () => resolve(reader.result as string);
        reader.onerror = () => resolve(null);
        reader.readAsDataURL(blob);
      });
    } catch (err) {
      console.error('use3DStructure: Failed to export PNG:', err);
      return null;
    }
  }

  /**
   * Get residue numbers of currently displayed variant markers
   *
   * Useful for syncing filter state with 3D markers - returns which
   * residues currently have markers displayed.
   *
   * @returns Array of residue numbers that have variant markers
   */
  function getVariantMarkerResidues(): number[] {
    const residues: number[] = [];
    for (const key of representations.keys()) {
      if (key.startsWith('variant-')) {
        const residue = parseInt(key.replace('variant-', ''), 10);
        if (!isNaN(residue)) {
          residues.push(residue);
        }
      }
    }
    return residues;
  }

  /**
   * Cleanup Stage and release WebGL context (STRUCT3D-08)
   *
   * CRITICAL: Must be called before component unmount to prevent WebGL context leak.
   */
  function cleanup(): void {
    loadId++; // a load still in flight must not write to the disposed viewer
    window.removeEventListener('resize', handleResize);

    // Disconnect ResizeObserver to prevent memory leaks
    if (resizeObserver) {
      resizeObserver.disconnect();
      resizeObserver = null;
    }

    disposeStage();

    structureComponent = null;
    initialOrientation = null;
    representations.clear();
    isInitialized.value = false;
    isLoading.value = false;
    isBuilding.value = false;
    error.value = null;
  }

  onBeforeUnmount(() => {
    cleanup();
  });

  // Initialize Stage when container becomes available (lazy tab mount)
  // Bootstrap Vue Next <BTab lazy> mounts content asynchronously
  // onMounted may fire before container ref is populated
  watch(
    containerRef,
    (newVal) => {
      if (newVal && !isInitialized.value) {
        initStage();
      }
    },
    { immediate: true }
  );

  return {
    isInitialized: readonly(isInitialized),
    isLoading: readonly(isLoading),
    error: readonly(error),
    activeRepresentation: readonly(activeRepresentation),
    isBuilding: readonly(isBuilding),
    loadStructure,
    addVariantMarker,
    removeVariantMarker,
    clearAllVariantMarkers,
    setRepresentation,
    resetView,
    exportPNG,
    getVariantMarkerResidues,
    cleanup,
  };
}

export default use3DStructure;
