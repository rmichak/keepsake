"""Read-only check of the recognizer against faces the user confirmed.

Usage:  uv run --python 3.12 --with "numpy<2.4" scripts/eval_matcher.py [library folder]

For every confirmed face: hide it, score it against all the other confirmed faces exactly the
way Keepsake does (mean of the three closest examples per person, minus a penalty for the
years between the photos), and see who it would have been called. That gives, for any
threshold, how many faces would be named automatically and how many of those would be wrong.
"""
import os
import sqlite3
import sys

import numpy as np

library = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/Pictures/Keepsake Library")
db = sqlite3.connect("file:" + os.path.join(library, "Database/keepsake.sqlite") + "?mode=ro", uri=True)
YEAR = 365.25 * 86400.0

rows = db.execute("""
    SELECT face.id, face.personId, face.quality, face.embedding, asset.takenAt, asset.takenAtSource, face.assetId
    FROM face JOIN asset ON asset.id = face.assetId
    WHERE face.personId IS NOT NULL AND face.assignSource IN ('manual', 'confirmed') AND face.quality >= 0.22 AND face.w > 0
""").fetchall()
names = dict(db.execute("SELECT id, name FROM person").fetchall())
emb = np.stack([np.frombuffer(r[3], dtype=np.float32) for r in rows])
person = np.array([r[1] for r in rows])
quality = np.array([r[2] for r in rows])
reliable = np.array([r[5] in ("exif", "video", "sidecar", "filename", "manual") for r in rows])
time = np.array([r[4] if (r[4] is not None and rel) else np.nan for r, rel in zip(rows, reliable)])
n = len(rows)
print(f"confirmed faces used as ground truth: {n}  ({', '.join(f'{names[p]} {int((person == p).sum())}' for p in sorted(set(person), key=lambda p: -(person == p).sum()))})")

sims = emb @ emb.T
np.fill_diagonal(sims, -1.0)                     # a face is never its own example
gap = np.abs(time[:, None] - time[None, :]) / YEAR
penalty = np.where(np.isnan(gap), 0.0, np.minimum(gap * 0.006, 0.08))   # no birthdays set: the general rule
adj = np.where(sims > 0.15, sims - penalty, -1.0)

people = sorted(set(person))
scores = np.full((n, len(people)), -1.0)
for j, p in enumerate(people):
    cols = np.where(person == p)[0]
    part = np.sort(adj[:, cols], axis=1)[:, ::-1][:, :3]
    valid = part > -1.0
    counts = valid.sum(axis=1)
    sums = np.where(valid, part, 0.0).sum(axis=1)
    scores[:, j] = np.where(counts > 0, sums / np.maximum(counts, 1), -1.0)

order = np.argsort(scores, axis=1)[:, ::-1]
best = scores[np.arange(n), order[:, 0]]
second = scores[np.arange(n), order[:, 1]] if len(people) > 1 else np.zeros(n)
best_person = np.array(people)[order[:, 0]]
correct = best_person == person
margin = best - np.maximum(second, 0)

# the score each face gets for the true person, and the best score it gets for anyone else
true_idx = np.array([people.index(p) for p in person])
true_score = scores[np.arange(n), true_idx]
masked = scores.copy()
masked[np.arange(n), true_idx] = -1.0
wrong_score = masked.max(axis=1)
print(f"score for the right person: median {np.median(true_score):.2f}, 5th percentile {np.percentile(true_score, 5):.2f}, 1st percentile {np.percentile(true_score, 1):.2f}")
print(f"best score for a WRONG person: median {np.median(wrong_score):.2f}, 99th percentile {np.percentile(wrong_score, 99):.2f}, 99.9th {np.percentile(wrong_score, 99.9):.2f}, max {wrong_score.max():.2f}")

print("\nif faces were named automatically at score >= T with a lead >= M over the runner-up (quality >= 0.3):")
print("   T     M    named   of all   wrong   error rate")
for T in (0.50, 0.46, 0.44, 0.42, 0.40, 0.38, 0.36):
    for M in (0.07, 0.10):
        take = (best >= T) & (margin >= M) & (quality >= 0.3)
        wrong = int((take & ~correct).sum())
        print(f"  {T:.2f}  {M:.2f}  {int(take.sum()):6d}  {take.mean() * 100:5.1f}%  {wrong:5d}   {wrong / max(1, take.sum()) * 100:.3f}%")

# who gets confused with whom when it does go wrong (at the current suggestion level)
conf = {}
for i in np.where(~correct & (best >= 0.36))[0]:
    key = (names[person[i]], names[best_person[i]])
    conf[key] = conf.get(key, 0) + 1
if conf:
    print("\nmix-ups at score >= 0.36 (true -> called):", ", ".join(f"{a}->{b} x{c}" for (a, b), c in sorted(conf.items(), key=lambda kv: -kv[1])[:8]))

# the faces currently waiting as suggestions
sugg = db.execute("""
    SELECT face.suggestedScore, face.quality FROM face
    WHERE face.personId IS NULL AND NOT face.ignored AND face.suggestedPersonId IS NOT NULL
""").fetchall()
s = np.array([x[0] for x in sugg]); q = np.array([x[1] for x in sugg])
print(f"\nsuggestions waiting: {len(s)}")
for lo, hi in ((0.50, 2), (0.46, 0.50), (0.42, 0.46), (0.38, 0.42), (0.34, 0.38)):
    m = (s >= lo) & (s < hi)
    print(f"  score {lo:.2f}-{min(hi, 1):.2f}: {int(m.sum()):4d}   of which clear enough to trust (quality >= 0.3): {int((m & (q >= 0.3)).sum())}")
