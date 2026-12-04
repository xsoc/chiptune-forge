"""ConsoleAdaptive.Runtime in Python, for the checks that run our console
players in emulators (ay_check.py, sid_check.py). Plays a state table
(format in scripts/targets/console_adaptive.gd) frame by frame."""

OFF = 255
NONE = 255
NO_LOOP = 0xFFFF


class Runtime:
    def __init__(self, data):
        self.d = data
        self.channels = data[4]
        self.states = data[5]
        self.att = [0] * self.channels
        self.start()

    def w(self, at):
        return self.d[at] | (self.d[at + 1] << 8)

    def start(self):
        self.frame = self.bar = self.segment = 0
        self.state = self.pending = NONE
        self.recompute()

    def route(self, s):
        frm = self.state if self.state < self.states else self.states
        return self.d[self.w(22) + frm * self.states + s]

    def state_for(self, v):
        best, best_min = NONE, 0
        for s in range(self.states):
            lowest = self.d[self.w(20) + s]
            if lowest <= v and (best == NONE or lowest > best_min):
                best, best_min = s, lowest
        return best

    def set_state(self, s):
        if s >= self.states:
            return
        if s == self.state:
            self.pending = NONE
        elif self.route(s) == 0:
            self.state, self.pending = s, NONE
            self.recompute()
        else:
            self.pending = s

    def set_intensity(self, v):
        s = self.state_for(v)
        if s == self.state:
            self.pending = NONE
        elif s != NONE and s != self.pending:
            self.set_state(s)

    def clear_state(self):
        self.state = self.pending = NONE
        self.recompute()

    def call(self, kind, value=0):
        if kind == "state":
            self.set_state(value)
        elif kind == "intensity":
            self.set_intensity(value)
        else:
            self.clear_state()

    def step(self):
        if self.states == 0:
            return
        changed = False
        if self.frame >= self.w(12):
            if self.w(14) == NO_LOOP:
                return
            self.frame, self.bar, self.segment = self.w(14), 0, 0
            changed = True
        while self.bar + 1 < self.w(8) and self.frame >= self.w(self.w(16) + (self.bar + 1) * 2):
            self.bar += 1
        size = 2 + self.states * self.channels
        while self.segment + 1 < self.w(10) and self.bar >= self.w(self.w(18) + (self.segment + 1) * size):
            self.segment += 1
            changed = True
        if self.pending != NONE and self.frame == self.w(self.w(16) + self.bar * 2):
            if self.route(self.pending) != 2 or self.bar % 4 == 0:
                self.state, self.pending = self.pending, NONE
                changed = True
        if changed:
            self.recompute()
        self.frame += 1

    def recompute(self):
        at = self.w(18) + self.segment * (2 + self.states * self.channels) + 2 + self.state * self.channels
        for c in range(self.channels):
            self.att[c] = self.d[at + c] if self.state < self.states and self.w(10) > 0 else 0


def read_script(path):
    """Script lines: "<frame> state <n>", "<frame> intensity <v>",
    "<frame> clear"."""
    calls = {}
    for line in open(path):
        parts = line.split()
        if len(parts) >= 2:
            calls.setdefault(int(parts[0]), []).append((parts[1], int(parts[2]) if len(parts) > 2 else 0))
    return calls
