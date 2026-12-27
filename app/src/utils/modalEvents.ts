// app/src/utils/modalEvents.ts

/** The preventable event BootstrapVueNext passes to a modal's `@ok` / `@hide`. */
export interface ModalHideEvent {
  preventDefault: () => void;
  /** What asked for the hide ("ok", "cancel", "close", "esc", ...); empty for a programmatic one. */
  trigger?: string | null;
}

/**
 * Keeps a modal open against Cancel, X and Escape while its write is running.
 * A programmatic `hide()` has no trigger and always passes: that is how the
 * parent closes the modal once the write has succeeded.
 */
export function holdOpenWhile(busy: boolean, event: ModalHideEvent): void {
  if (busy && event.trigger) event.preventDefault();
}
