import { useToast as useBootstrapToast } from 'bootstrap-vue-next';
import type { ToastVariant } from '@/types/components';
import { extractApiErrorMessage } from '@/utils/api-errors';

/**
 * Composable for toast notifications with medical app error handling.
 * Error toasts (danger variant) force manual close to ensure critical messages are seen.
 *
 * This differs from useToastNotifications by implementing medical app requirements:
 * - Danger variant toasts never auto-hide (user must manually dismiss)
 * - Ensures critical error messages aren't missed
 *
 * @returns Toast notification methods
 */

interface ToastMethods {
  makeToast: (
    message: unknown,
    title?: string | null,
    variant?: ToastVariant | null,
    autoHide?: boolean,
    autoHideDelay?: number
  ) => void;
}

export default function useToast(): ToastMethods {
  const toast = useBootstrapToast();

  /**
   * Show a toast notification
   * @param message - Message to display (or object with message property)
   * @param title - Toast title
   * @param variant - Bootstrap variant (success, danger, warning, info)
   * @param autoHide - Whether to auto-dismiss (default: true, but false for danger)
   * @param autoHideDelay - Delay in ms before auto-hide (default: 3000)
   */
  const makeToast = (
    message: unknown,
    title: string | null = null,
    variant: ToastVariant | null = null,
    autoHide: boolean = true,
    autoHideDelay: number = 3000
  ): void => {
    // Skip errors already handled by the 401 interceptor (redirect to login)
    if (
      typeof message === 'object' &&
      message !== null &&
      '__handled401' in message &&
      (message as Record<string, unknown>).__handled401 === true
    ) {
      return;
    }

    // Extract meaningful message from various error shapes (Axios errors, Error objects, strings)
    const body =
      typeof message === 'object' && message !== null
        ? extractApiErrorMessage(message, String(message))
        : String(message);

    // For error toasts (danger variant), disable auto-hide per medical app requirements.
    // BootstrapVueNext shows persistent toasts with boolean true; negative numeric
    // countdown values no longer render.
    const isErrorToast = variant === 'danger';
    const shouldAutoHide = isErrorToast ? false : autoHide;
    const toastClass = ['app-toast', variant ? `app-toast--${variant}` : '']
      .filter(Boolean)
      .join(' ');

    toast.create({
      title,
      body,
      variant,
      position: 'top-end',
      appendToast: true,
      toastClass,
      headerClass: 'app-toast__header',
      bodyClass: 'app-toast__body',
      isStatus: !isErrorToast,
      noProgress: !shouldAutoHide,
      modelValue: shouldAutoHide ? autoHideDelay : true,
    });
  };

  return { makeToast };
}
