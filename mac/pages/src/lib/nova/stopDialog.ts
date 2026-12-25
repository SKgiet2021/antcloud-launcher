import "./stopDialog.css";

export interface ConfirmDialogOptions {
  title: string;
  body: string;
  confirmLabel?: string;
  cancelLabel?: string;
}

let dialogSequence = 0;

export async function confirmActionDialog(options: ConfirmDialogOptions): Promise<boolean> {
  if (typeof window === "undefined" || typeof document === "undefined" || !document.body) {
    return false;
  }

  const id = ++dialogSequence;
  const titleId = `nova-confirm-title-${id}`;
  const bodyId = `nova-confirm-body-${id}`;

  const dialog = document.createElement("dialog");
  dialog.className = "nova-confirm-dialog";
  dialog.setAttribute("role", "alertdialog");
  dialog.setAttribute("aria-labelledby", titleId);
  dialog.setAttribute("aria-describedby", bodyId);

  const title = document.createElement("h2");
  title.id = titleId;
  title.className = "nova-confirm-title";
  title.textContent = options.title;

  const body = document.createElement("p");
  body.id = bodyId;
  body.className = "nova-confirm-body";
  body.textContent = options.body;

  const actions = document.createElement("div");
  actions.className = "nova-confirm-actions";

  const cancel = document.createElement("button");
  cancel.type = "button";
  cancel.className = "btn btn-quiet nova-confirm-cancel";
  cancel.dataset.action = "cancel";
  cancel.textContent = options.cancelLabel ?? "Cancel";

  const confirm = document.createElement("button");
  confirm.type = "button";
  confirm.className = "btn nova-confirm-stop";
  confirm.dataset.action = "confirm";
  confirm.textContent = options.confirmLabel ?? "Stop PC";

  actions.append(cancel, confirm);
  dialog.append(title, body, actions);

  const opener = document.activeElement instanceof HTMLElement ? document.activeElement : null;

  return new Promise<boolean>((resolve) => {
    let settled = false;
    let opened = false;

    const cleanup = () => {
      dialog.removeEventListener("keydown", onKeyDown);
      dialog.removeEventListener("cancel", onCancel);
      dialog.removeEventListener("click", onClick);
      cancel.removeEventListener("click", onCancel);
      confirm.removeEventListener("click", onConfirm);

      if (opened) {
        try {
          dialog.close();
        } catch {
          // The dialog may already have been closed by the host.
        }
      }
      dialog.remove();

      if (opener && opener.isConnected && typeof opener.focus === "function") {
        opener.focus();
      }
    };

    const finish = (approved: boolean) => {
      if (settled) return;
      settled = true;
      cleanup();
      resolve(approved);
    };

    const onCancel = (event?: Event) => {
      event?.preventDefault();
      finish(false);
    };

    const onConfirm = (event?: Event) => {
      event?.preventDefault();
      finish(true);
    };

    const onClick = (event: MouseEvent) => {
      if (event.target === dialog) finish(false);
    };

    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key === "Escape") {
        event.preventDefault();
        event.stopPropagation();
        finish(false);
        return;
      }
      if (event.key === "Enter") {
        event.preventDefault();
        return;
      }
      if (event.key === "Tab") {
        const focusables = [cancel, confirm];
        const index = focusables.indexOf(document.activeElement as HTMLButtonElement);
        let next: number;
        if (event.shiftKey) {
          next = index <= 0 ? focusables.length - 1 : index - 1;
        } else {
          next = index === -1 || index === focusables.length - 1 ? 0 : index + 1;
        }
        event.preventDefault();
        focusables[next].focus();
      }
    };

    dialog.addEventListener("keydown", onKeyDown);
    dialog.addEventListener("cancel", onCancel);
    dialog.addEventListener("click", onClick);
    cancel.addEventListener("click", onCancel);
    confirm.addEventListener("click", onConfirm);

    try {
      if (typeof dialog.showModal !== "function") {
        finish(false);
        return;
      }
      document.body.append(dialog);
      dialog.showModal();
      opened = true;
    } catch {
      finish(false);
      return;
    }

    cancel.focus();
  });
}
