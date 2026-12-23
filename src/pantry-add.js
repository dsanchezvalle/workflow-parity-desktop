function addItem(doc, name) {
  const trimmed = name.trim();
  if (!trimmed) return false;
  const li = doc.createElement("li");
  const parts = [
    ["pantry-name", trimmed],
    ["pantry-qty", "×1"],
    ["pantry-when", "No date"],
  ];
  for (const [className, text] of parts) {
    const span = doc.createElement("span");
    span.className = className;
    span.textContent = text;
    li.append(span, " ");
  }
  doc.getElementById("pantry-list").prepend(li);
  return true;
}

function initQuickAdd(doc) {
  const form = doc.getElementById("add-form");
  const input = doc.getElementById("add-name");
  doc.getElementById("add-open").addEventListener("click", () => {
    form.hidden = false;
    input.focus();
  });
  form.addEventListener("submit", (event) => {
    event.preventDefault();
    if (addItem(doc, input.value)) form.reset();
    input.focus();
  });
}

if (typeof document !== "undefined") initQuickAdd(document);
if (typeof module !== "undefined") module.exports = { addItem, initQuickAdd };
