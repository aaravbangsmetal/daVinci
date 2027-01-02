"""Deterministic model of the match index. Does not execute Swift or emulate Unicode search."""
import random

def full_scan(lines, query):
    return [(i, key, cols[j], cols[j+1]) for i, (key, text, cols) in enumerate(lines)
            for j, ch in enumerate(text) if ch == query]

def reference_view(matches, frame):
    return [(frame.index(key), i, start, end) for i, (_, key, start, end) in enumerate(matches)
            if key in frame]

class Index:
    def __init__(self, cap):
        self.cap = cap
        self.lines = []
        self.reset('x')

    def reset(self, query):
        self.query = query
        self.n = self.count = 0
        self.matches = []
        self.by_id = {}
        self.repeated = False
        self.current = None

    def update(self, new):
        common = 0
        while common < min(self.n, len(new)) and self.lines[common] == new[common]:
            common += 1
        self.lines = new
        if common == self.n:
            return
        if common == 0 or self.count > self.cap or self.repeated:
            self.reset(self.query)
            return
        while self.matches and self.matches[-1][0] >= common:
            start, end = self.by_id.pop(self.matches[-1][1])
            assert end == len(self.matches)
            del self.matches[start:]
        self.count = len(self.matches)
        self.n = common
        if self.current is not None and self.current >= self.count:
            self.current = 0 if self.matches else None

    def step(self, limit):
        for i in range(self.n, min(len(self.lines), self.n + limit)):
            key, text, cols = self.lines[i]
            start = len(self.matches)
            for j, ch in enumerate(text):
                if ch == self.query:
                    self.count += 1
                    if len(self.matches) < self.cap:
                        self.matches.append((i, key, cols[j], cols[j+1]))
                        if self.current is None:
                            self.current = 0
            if start < len(self.matches) and not self.repeated:
                if key in self.by_id:
                    self.repeated = True
                    self.by_id.clear()
                else:
                    self.by_id[key] = (start, len(self.matches))
            self.n += 1

    def project(self, frame):
        if len(self.by_id) == 1:
            key = self.matches[0][1]
            if key not in frame:
                return []
            row = frame.index(key)
            return [(row, i, start, end) for i, (_, _, start, end) in enumerate(self.matches)]
        rows = {}
        for i, key in enumerate(frame):
            rows.setdefault(key, i)
        if self.repeated:
            return [(rows[key], i, start, end) for i, (_, key, start, end) in enumerate(self.matches)
                    if key in rows]
        spans = sorted((self.by_id[key], row) for key, row in rows.items() if key in self.by_id)
        return [(row, i, *self.matches[i][2:]) for (start, end), row in spans for i in range(start, end)]

def run():
    rng = random.Random(284923)
    checks = 0
    def make_line(key):
        text = ''.join(rng.choices('xy ', k=rng.randrange(9)))
        cols = [0]
        for _ in text:
            cols.append(cols[-1] + rng.randint(1, 2))
        return key, text, tuple(cols)

    for cap in (0, 1, 2, 5, 15, 32, 200000):
        for trial in range(100):
            model = Index(cap)
            model.update([make_line(i) for i in range(15)])
            for step in range(100):
                new = model.lines[:]
                action = rng.randrange(10)
                if action == 0:
                    model.reset(rng.choice('xy'))
                elif action == 1:
                    rng.shuffle(new)
                elif action == 2:
                    new = new[rng.randrange(len(new)+1):]
                elif action == 3 and new:
                    j = rng.randrange(len(new))
                    new[j] = make_line(new[j][0])
                elif action == 4 and new:
                    new[-1] = make_line(new[-1][0])
                elif action == 5 and model.matches:
                    model.current = (model.current + 1) % len(model.matches)
                elif action < 9:
                    new.append(make_line(rng.randrange(18)))
                else:
                    new.extend(make_line(key) for key in range(30, 37))
                model.update(new)
                for limit in (0, rng.randint(1, 7)):
                    model.step(limit)
                    expected = full_scan(new[:model.n], model.query)
                    assert model.matches == expected[:cap] and model.count == len(expected)
                    assert (model.current is None) == (not model.matches)
                    assert model.current is None or 0 <= model.current < len(model.matches)
                    frame = rng.choices(range(38), k=rng.randrange(16))
                    assert model.project(frame) == reference_view(expected[:cap], frame)
                    checks += 1
            model.step(len(model.lines))
            expected = full_scan(model.lines, model.query)
            assert model.matches == expected[:cap] and model.count == len(expected)
    print(f'{checks:,} state checks and 700 final searches passed (Python model).')
    rows, viewport, per_row = 20000, 40, 10
    comparisons = ((rows - viewport) * viewport + viewport * (viewport + 1) // 2) * per_row
    print(f'Fixture: {rows:,} rows, {rows*per_row:,} hits, last {viewport} rows visible.')
    print(f'Baseline: {comparisons:,} line-ID comparisons in one projection.')
    print(f'Indexed: build {viewport} frame entries, look up {viewport} ranges, sort {viewport} spans, emit {viewport*per_row} hits.')
    print('Operation counts only. Run the Swift harness for native measurements.')

if __name__ == '__main__':
    run()
