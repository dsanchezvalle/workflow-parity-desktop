const SOON_DAYS = 3;

function statusOf(daysLeft) {
  const days = parseInt(daysLeft, 10);
  if (days < 0) return "expired";
  if (days >= 0 && days <= SOON_DAYS) return "soon";
  return "other";
}

function renderCounters(doc) {
  const rows = doc.querySelectorAll("#pantry-list > li");
  const statuses = Array.from(rows, (row) => statusOf(row.dataset.daysLeft));
  const count = (status) => statuses.filter((s) => s === status).length;
  doc.getElementById("count-expired").textContent = count("expired");
  doc.getElementById("count-soon").textContent = count("soon");
}

if (typeof document !== "undefined") renderCounters(document);
if (typeof module !== "undefined") module.exports = { statusOf, renderCounters };
