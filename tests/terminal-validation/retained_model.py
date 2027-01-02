"""Compare the retained viewport shortcut with the original merge rule."""
from itertools import product
from random import Random


def unique(rows):
    return len({key for key, _ in rows}) == len(rows)


def baseline(old, incoming, limit):
    if not incoming:
        return old
    ids = {key for key, _ in incoming}
    for index, (key, _) in enumerate(old):
        if key in ids:
            tail = tuple(row for row in old[index + 1:] if row[0] not in ids)
            return (old[:index] + incoming + tail)[-limit:]
    return incoming[-limit:]


def check(old, known_unique, incoming, limit):
    expected = baseline(old, incoming, limit)
    start = len(old) - len(incoming)
    if not incoming:
        actual, changed = old, False
    elif known_unique and start >= 0 and all(
        old[start + i][0] == row[0] for i, row in enumerate(incoming)
    ):
        rows = list(old)
        changed = False
        for i, row in enumerate(incoming, start):
            if rows[i] != row:
                rows[i] = row
                changed = True
        actual = tuple(rows)
    else:
        ids = {key for key, _ in incoming}
        overlaps = any(key in ids for key, _ in old)
        known_unique = unique(incoming) and (known_unique or not overlaps)
        actual = baseline(old, incoming, limit)
        changed = actual != old
    assert actual == expected and changed == (expected != old)
    assert not known_unique or unique(actual)
    return actual, known_unique


def run():
    alphabet = list(product(range(2), repeat=2))
    samples = [s for size in range(5) for s in product(alphabet, repeat=size)]
    exhaustive = 0
    for limit in range(1, 5):
        for initial, incoming in product(samples, repeat=2):
            old = initial[-limit:]
            check(old, unique(old), incoming, limit)
            exhaustive += 1

    rng = Random(284)
    steps = 0
    for _ in range(250):
        limit = rng.randint(1, 32)
        old, known_unique = (), True
        for _ in range(100):
            choice = rng.randrange(6)
            if choice == 0:
                old, known_unique = (), True
            if old and choice in (1, 2):
                suffix = old[-rng.randint(1, len(old)):]
                incoming = tuple((key, rng.randrange(4)) for key, _ in suffix)
            else:
                incoming = tuple((rng.randrange(20), rng.randrange(4))
                                 for _ in range(rng.randrange(12)))
            old, known_unique = check(old, known_unique, incoming, limit)
            steps += 1
    print(f"{exhaustive:,} exhaustive merges and {steps:,} stateful steps passed.")


if __name__ == "__main__":
    run()
