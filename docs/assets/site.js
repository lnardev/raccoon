"use strict";

// The buttons stay hidden without JavaScript, so none is shown dead.
for (const button of document.querySelectorAll(".copy")) {
  button.hidden = false;
  button.addEventListener("click", async () => {
    const command = button.closest(".command").querySelector("code").textContent.trim();
    try {
      await navigator.clipboard.writeText(command);
      button.textContent = "Copied";
    } catch {
      button.textContent = "Copy manually";
    }
    setTimeout(() => { button.textContent = "Copy"; }, 2000);
  });
}
