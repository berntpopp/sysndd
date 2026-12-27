<!-- views/admin/ManageAbout.vue -->
<template>
  <AuthenticatedPageShell
    title="Manage About Page"
    description="Edit the public About page as Markdown sections, then publish."
    content-class="authenticated-route-content"
    full-width
  >
    <BContainer fluid class="p-0">
      <AdminOperationPanel
        title="Publication Status"
        :meta="statusMeta"
        description="Use Markdown for formatting and drag sections to reorder. Changes auto-save as drafts."
        icon="bi-file-earmark-richtext"
      >
        <template #actions>
          <BButton
            v-b-tooltip.hover
            size="sm"
            variant="outline-secondary"
            title="Save as draft"
            :disabled="isSaving || isPublishing || sections.length === 0"
            @click="handleSaveDraft"
          >
            <BSpinner v-if="isSaving" small />
            <i v-else class="bi bi-save" />
            Save Draft
          </BButton>
          <BButton
            v-b-tooltip.hover
            size="sm"
            variant="success"
            title="Publish content"
            :disabled="isSaving || isPublishing || sections.length === 0"
            @click="handlePublish"
          >
            <BSpinner v-if="isPublishing" small />
            <i v-else class="bi bi-globe" />
            Publish
          </BButton>
          <BButton
            v-b-tooltip.hover
            size="sm"
            variant="outline-primary"
            title="View live About page"
            aria-label="View live About page (opens in a new tab)"
            :href="'/About'"
            target="_blank"
          >
            <i class="bi bi-eye" aria-hidden="true" />
          </BButton>
        </template>

        <!-- Status Messages -->
        <BAlert
          v-if="error"
          :model-value="true"
          variant="danger"
          dismissible
          class="mb-3"
          @close="error = null"
        >
          <i class="bi bi-exclamation-triangle me-2" />
          {{ error }}
        </BAlert>

        <BAlert v-if="versionConflict" :model-value="true" variant="warning" class="mb-3">
          <i class="bi bi-exclamation-triangle me-2" />
          {{ versionConflict }}
          <div class="mt-2">
            <p class="mb-2">
              Your text is still here. Copy what you want to keep before you go on.
            </p>
            <BButton
              size="sm"
              variant="outline-danger"
              data-testid="load-published"
              :disabled="isLoading"
              @click="loadPublished"
            >
              Replace my text with the published version
            </BButton>
          </div>
        </BAlert>

        <BAlert
          v-if="successMessage"
          :model-value="true"
          variant="success"
          dismissible
          class="mb-3"
          @close="successMessage = null"
        >
          <i class="bi bi-check-circle me-2" />
          {{ successMessage }}
        </BAlert>

        <BAlert v-if="!apiAvailable" :model-value="true" variant="info" class="mb-3">
          <i class="bi bi-info-circle me-2" />
          <strong>CMS API not available.</strong>
          The About page content management API is not configured. Showing default sections for
          preview. Once the API is set up, you can edit and publish content.
        </BAlert>

        <!-- Loading State (only after 300 ms, so a fast load never flashes) -->
        <div v-if="showLoading" class="text-center py-5" role="status">
          <BSpinner variant="primary" />
          <p class="mt-2 text-muted">Loading content…</p>
        </div>

        <!-- Main Content -->
        <template v-else-if="!isLoading">
          <!-- Last saved indicator -->
          <div v-if="lastSavedAt" class="text-muted small mb-3">
            <i class="bi bi-clock-history me-1" aria-hidden="true" />
            Last saved: {{ formatDateTime(lastSavedAt) }}
          </div>

          <!-- Section List -->
          <template v-if="sections.length > 0">
            <SectionList
              :sections="sections"
              @update:sections="handleSectionsUpdate"
              @section-blur="handleAutosave"
            />
          </template>

          <!-- Empty State -->
          <div v-else class="text-center py-5">
            <i class="bi bi-file-earmark-plus display-4 text-muted mb-3 d-block" />
            <p class="text-muted mb-3">No sections yet. Add your first section to get started.</p>
            <BButton variant="primary" @click="addInitialSection">
              <i class="bi bi-plus-lg me-1" />
              Add First Section
            </BButton>
          </div>
        </template>
      </AdminOperationPanel>

      <!-- Publish Confirmation Modal -->
      <BModal
        v-model="showPublishModal"
        title="Publish Content"
        ok-title="Publish"
        ok-variant="success"
        @ok="confirmPublish"
      >
        <p>Are you sure you want to publish these changes?</p>
        <p class="text-muted small mb-0">
          This will update the public About page with {{ sections.length }} section{{
            sections.length !== 1 ? 's' : ''
          }}.
        </p>
      </BModal>
    </BContainer>
  </AuthenticatedPageShell>
</template>

<script setup lang="ts">
import AuthenticatedPageShell from '@/components/layout/AuthenticatedPageShell.vue';
import AdminOperationPanel from '@/components/admin/AdminOperationPanel.vue';
import { computed, ref, onMounted, onBeforeUnmount } from 'vue';
import { useHead } from '@unhead/vue';
import { useCmsContent } from '@/composables';
import type { AboutSection } from '@/types';
import SectionList from '@/components/cms/SectionList.vue';
import { SYSNDD_PREPRINT, formatPreprintCitation } from '@/constants/publication';
import { formatDateTime, useDelayedFlag } from './adminDisplay';

useHead({ title: 'Manage About Page' });

// CMS content composable
const {
  sections,
  isLoading,
  isSaving,
  isPublishing,
  error,
  lastSavedAt,
  currentVersion,
  isDraft,
  apiAvailable,
  versionConflict,
  loadDraft,
  loadPublished,
  saveDraft,
  saveDraftIfEdited,
  publish,
  addSection,
} = useCmsContent();

const showPublishModal = ref(false);
const successMessage = ref<string | null>(null);
const defaultPreviewActive = ref(false);
const statusMeta = computed(() =>
  [
    isDraft.value ? 'Draft' : 'Published',
    currentVersion.value ? `v${currentVersion.value}` : null,
    `${sections.value.length} section${sections.value.length !== 1 ? 's' : ''}`,
  ].filter((item): item is string => Boolean(item))
);

// Default sections matching the current About page content
const defaultSections: AboutSection[] = [
  {
    section_id: 'creators',
    title: 'About SysNDD and its creators',
    icon: 'bi-people',
    content: `The SysNDD database is based on some content of its predecessor database, SysID.

The concept for a curated gene collection and database with the goal to facilitate research and diagnostics into NDDs has been conceived by Annette Schenck and Christiane Zweier.

In 2009, they established SysID with a manually curated catalog of published genes implicated in neurodevelopmental disorders (NDDs).

## Affiliations

- **Christiane Zweier:** Human Genetics at the University/University Hospital Bern, Switzerland
- **Bernt Popp:** Berlin Institute of Health (BIH) at Charite Berlin, Germany
- **Annette Schenck:** Radboud university medical center, Nijmegen, the Netherlands`,
    sort_order: 0,
  },
  {
    section_id: 'citation',
    title: 'Citation Policy',
    icon: 'bi-journal-text',
    content: `Please cite the SysNDD preprint when you use SysNDD:

> ${formatPreprintCitation(SYSNDD_PREPRINT)}

When you refer to the predecessor database SysID, cite in addition:

> Kochinke K, Zweier C, Nijhof B, et al. Systematic Phenomics Analysis Deconvolutes Genes Mutated in Intellectual Disability into Biologically Coherent Modules. Am J Hum Genet. 2016;98(1):149-64.`,
    sort_order: 1,
  },
  {
    section_id: 'funding',
    title: 'Support and Funding',
    icon: 'bi-cash-stack',
    content: `## Current Support

- DFG grant PO2366/2-1 to Bernt Popp
- DFG grant ZW184/6-1 to Christiane Zweier
- ITHACA ERN through Alain Verloes

## Previous Support

- European Union's FP7 GenCoDys (HEALTH-241995)
- NWO VIDI and TOP grants (917-96-346, 912-12-109)
- DFG grants ZW184/1-1 and -2`,
    sort_order: 2,
  },
  {
    section_id: 'news',
    title: 'News and Updates',
    icon: 'bi-megaphone',
    content: `**2022-05-07** - First SysNDD native data update. Deprecating SysID. SysNDD now in usable beta mode.

**2021-11-09** - Several updates to the APP, API and DB preparing it for re-review mode.

**2021-08-16** - SysNDD is currently in alpha development status.`,
    sort_order: 3,
  },
  {
    section_id: 'credits',
    title: 'Credits and acknowledgement',
    icon: 'bi-award',
    content: `We acknowledge Martijn Huynen and members of the Huynen and Schenck groups at the Radboud University Medical Center Nijmegen for building SysID.

We thank all past users for constructive feedback.

Alain Verloes and ERN ITHACA provide valuable support for data integration with Orphanet.`,
    sort_order: 4,
  },
  {
    section_id: 'disclaimer',
    title: 'Disclaimer',
    icon: 'bi-shield-exclamation',
    content: `The Department of Human Genetics makes no representation about the suitability or accuracy of this software or data for any purpose.

**Responsible for this website:** Bernt Popp (admin [at] sysndd.org)

**Responsible for this project:** Christiane Zweier (curator [at] sysndd.org)

**Address:** Universitatsklinik fur Humangenetik, Inselspital, Freiburgstrasse 15, 3010 Bern, Switzerland`,
    sort_order: 5,
  },
  {
    section_id: 'contact',
    title: 'Contact',
    icon: 'bi-envelope',
    content: `If you have technical problems using SysNDD or requests regarding the data or functionality, please contact us at:

**support [at] sysndd.org**`,
    sort_order: 6,
  },
];

// Load content on mount
onMounted(async () => {
  const loaded = await loadDraft();
  // If API not available or no sections, use defaults
  if (!loaded || sections.value.length === 0) {
    sections.value = [...defaultSections];
    defaultPreviewActive.value = true;
  } else {
    defaultPreviewActive.value = false;
  }
});

// Autosave of edits, on blur and on navigate away. The default sections shown
// for an empty or unavailable CMS are a preview, not an edit.
async function handleAutosave() {
  if (apiAvailable.value && !defaultPreviewActive.value) await saveDraftIfEdited();
}
onBeforeUnmount(handleAutosave);

const showLoading = useDelayedFlag(isLoading);

// Handle sections update
function handleSectionsUpdate(updated: AboutSection[]) {
  sections.value = updated;
  defaultPreviewActive.value = false;
}

// Handle save draft button
async function handleSaveDraft() {
  if (!apiAvailable.value) {
    successMessage.value = 'Preview mode - API not available for saving';
    setTimeout(() => {
      successMessage.value = null;
    }, 3000);
    return;
  }
  const success = await saveDraft();
  if (success) {
    successMessage.value = 'Draft saved successfully';
    setTimeout(() => {
      successMessage.value = null;
    }, 3000);
  }
}

// Handle publish button - show confirmation modal
function handlePublish() {
  if (!apiAvailable.value) {
    successMessage.value = 'Preview mode - API not available for publishing';
    setTimeout(() => {
      successMessage.value = null;
    }, 3000);
    return;
  }
  showPublishModal.value = true;
}

// Confirm publish from modal
async function confirmPublish() {
  showPublishModal.value = false;
  const success = await publish();
  if (success) {
    successMessage.value = 'Content published successfully!';
    setTimeout(() => {
      successMessage.value = null;
    }, 5000);
  }
}

// Add first section
function addInitialSection() {
  addSection({
    section_id: 'section-' + Date.now(),
    title: 'New Section',
    icon: 'bi-info-circle',
    content: '# Welcome\n\nStart editing your content here...',
  });
}
</script>
