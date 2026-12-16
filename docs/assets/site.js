"use strict";

// The buttons stay hidden without JavaScript, so none is shown dead.
for (const button of document.querySelectorAll(".copy")) {
  button.hidden = false;
  button.addEventListener("click", async () => {
    button.disabled = true;
    const command = button.closest(".command").querySelector("code").textContent.trim();
    try {
      await navigator.clipboard.writeText(command);
      button.textContent = "Copied";
    } catch {
      button.textContent = "Copy manually";
    }
    setTimeout(() => {
      button.textContent = "Copy";
      button.disabled = false;
    }, 2000);
  });
}

// Mark the header link of the section in view. Without the observer nothing is marked.
if (typeof IntersectionObserver === "function") {
  const sections = new Map();
  for (const link of document.querySelectorAll('nav a:not(.button)[href^="#"]')) {
    const section = document.getElementById(link.getAttribute("href").slice(1));
    if (section) sections.set(section, link);
  }
  // The hero has no link, so scrolling back to the top clears the mark.
  const hero = document.querySelector(".hero");
  if (hero) sections.set(hero, null);
  const observer = new IntersectionObserver((entries) => {
    for (const entry of entries) {
      if (!entry.isIntersecting || !sections.has(entry.target)) continue;
      for (const link of sections.values()) link?.removeAttribute("aria-current");
      sections.get(entry.target)?.setAttribute("aria-current", "true");
    }
  }, { rootMargin: "-40% 0px -55% 0px" });
  for (const section of sections.keys()) observer.observe(section);
}
