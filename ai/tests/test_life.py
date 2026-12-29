"""Body, feelings, sleep, family and the full population tick."""
import numpy as np
import pytest

from aiworld import tuning
from aiworld.body import ORGANS
from aiworld.interface import (ACTION_DIM, SENSOR_DIM, SensorFrame, WorldEvents, action_index,
                               intero_index, sound_index)
from aiworld.population import Population
from aiworld.stubworld import BerryField

T = tuning.load()


@pytest.fixture
def pop():
    p = Population(seed=3, capacity=24)
    p.seed(12)
    return p


def blank(p):
    return SensorFrame.empty(p.capacity)


def test_seed_population(pop):
    assert pop.alive.sum() == 12
    assert set(pop.species[pop.alive]) == {0, 1, 2}
    assert pop.ph.male[pop.alive].sum() == 6
    info = pop.inspect(0)
    assert info["brain"]["hidden"] >= T.brain.min_hidden
    assert len(info["dna_mendel_copies"]["eye_colour"]) == 2


def test_tick_shapes_and_sleepers_dont_move(pop):
    pop.drives.asleep[1] = True
    pop.drives.sleep_pressure[1] = 1.0
    acts, _ = pop.tick(blank(pop), WorldEvents(), time_of_day=3600.0)
    assert acts.values.shape == (pop.capacity, ACTION_DIM)
    assert np.all(np.abs(acts.values) <= 1.0)
    assert np.all(acts.values[1] == 0.0)
    assert np.all(acts.values[~pop.alive] == 0.0)


def test_interoception_is_filled_by_the_core(pop):
    pop.body.stomach[0] = 0.1
    pop.tick(blank(pop), WorldEvents(), time_of_day=3600.0)
    x = pop.window.X[pop.window.k - 1]
    assert x[0, pop.nerve.index(intero_index("hunger"))] == pytest.approx(0.9, abs=0.01)


def test_bigger_brain_costs_more_food(pop):
    small = pop.body.burn_rate(pop.ph, np.full(pop.capacity, 8), np.full(pop.capacity, 4))
    big = pop.body.burn_rate(pop.ph, np.full(pop.capacity, 48), np.full(pop.capacity, 24))
    assert np.all(big > small)


def test_cooking_helps_small_guts(pop):
    i = 0
    pop.ph.values["gut"][i] = 0.6
    pop.body.stomach[i] = 0.0
    ev = WorldEvents(ate_kcal=np.full(pop.capacity, 0.2, np.float32))
    pop.body.tick(0.5, pop.alive, pop.ph, pop.ph.hidden_units, pop.ph.memory_units, ev, pop.drives.asleep)
    raw = pop.body.stomach[i]
    pop.body.stomach[i] = 0.0
    ev.ate_cooked = np.ones(pop.capacity, np.float32)
    pop.body.tick(0.5, pop.alive, pop.ph, pop.ph.hidden_units, pop.ph.memory_units, ev, pop.drives.asleep)
    assert pop.body.stomach[i] > raw * 2


def test_starvation_kills(pop):
    pop.body.stomach[:] = 0.0
    pop.body.fat[:] = 0.0
    alive = pop.alive.copy()
    dead = []
    for _ in range(200):
        dead += pop.body.tick(600.0, alive, pop.ph, pop.ph.hidden_units, pop.ph.memory_units, WorldEvents(), pop.drives.asleep)
        if dead:
            break
    assert dead and pop.body.cause[dead[0]] in ("starvation", "heart failure", "brain failure")


def test_aging_kills_around_max_age():
    # no hunger/thirst so only old age can kill
    t = T.override(drives={"hunger_per_sec": 0.0, "thirst_per_sec": 0.0},
                   brain={"cost": {"per_hidden": 0.0, "per_memory": 0.0}})
    p = Population(t, seed=4, capacity=24)
    p.seed(12)
    alive = p.alive.copy()
    p.body.age[:] = 0
    years = p.body.sec_per_year
    died_at = {}
    for _ in range(400):
        for s in p.body.tick(0.1 * years, alive, p.ph, p.ph.hidden_units, p.ph.memory_units, WorldEvents(), p.drives.asleep):
            died_at.setdefault(s, p.body.age_years()[s])
            alive[s] = False
        if not alive.any():
            break
    ages = np.array(list(died_at.values()))
    assert len(ages) == 12
    assert 22 < ages.min() and ages.max() < 36


def test_curiosity_fades_when_predictable():
    p = Population(seed=0, capacity=4)
    d = p.drives
    alive = np.ones(4, bool)
    first = d.curiosity(np.full(4, 0.5, np.float32), alive).mean()
    # error keeps dropping (learning) -> pays; then it's predictable -> stops paying
    for e in np.linspace(0.5, 0.0, 200):
        mid = d.curiosity(np.full(4, e, np.float32), alive)
    for _ in range(2000):
        late = d.curiosity(np.zeros(4, np.float32), alive)
    assert mid.mean() > late.mean()
    assert late.mean() < 0.01
    # pure noise you can never predict: no learning progress, novelty part is small & capped
    for _ in range(3000):
        noisy = d.curiosity(np.full(4, 0.8, np.float32), alive)
    assert noisy.mean() < first


def test_sleep_is_chosen_not_forced(pop):
    d = pop.drives
    i = 0
    d.sleep_pressure[i] = 0.1                    # not tired
    want = np.zeros(pop.capacity, bool); want[i] = True
    none = np.zeros(pop.capacity, np.float32)
    d.update_sleep(0.5, 3600.0, pop.ph, pop.alive, want, none, none, pop.body.temp)
    assert not d.asleep[i]                       # lying down but can't fall asleep
    d.sleep_pressure[i] = 0.9                    # tired, but doesn't choose to
    d.update_sleep(0.5, 3600.0, pop.ph, pop.alive, np.zeros(pop.capacity, bool), none, none, pop.body.temp)
    assert not d.asleep[i]
    d.update_sleep(0.5, 3600.0, pop.ph, pop.alive, want, none, none, pop.body.temp)
    assert d.asleep[i]                           # tired + chooses = sleeps
    # loud noise wakes you
    startled = none.copy(); startled[i] = 1.0
    d.update_sleep(0.5, 3600.0, pop.ph, pop.alive, want, startled, none, pop.body.temp)
    assert not d.asleep[i]


def test_dangerous_cold_or_heat_wakes_sleepers(pop):
    """The world says how warm the bodies are; 27 degrees used to be slept through."""
    d = pop.drives
    d.sleep_pressure[:] = 0.7                    # tired, but not worn out
    d.asleep[:] = pop.alive
    ev = WorldEvents()
    ev.body_temp = np.full(pop.capacity, 37.0, np.float32)
    ev.body_temp[0], ev.body_temp[1], ev.body_temp[2] = 27.0, 40.5, 36.0
    for _ in range(3):
        pop.tick(blank(pop), ev, time_of_day=3600.0)
    assert not d.asleep[0] and not d.asleep[1]
    assert d.asleep[2] and d.asleep[3]           # a bit chilly is no reason to get up
    # and they don't choose to go back to sleep while it is still dangerous
    none = np.zeros(pop.capacity, np.float32)
    d.asleep[:] = False
    d.update_sleep(0.5, 3600.0, pop.ph, pop.alive, np.ones(pop.capacity, bool), none, none, pop.body.temp)
    assert not d.asleep[0] and d.asleep[3]


def test_wakes_up_on_its_own_after_resting(pop):
    d = pop.drives
    d.asleep[:] = pop.alive
    d.sleep_pressure[:] = 0.3
    none = np.zeros(pop.capacity, np.float32)
    awake_at = None
    day = pop.sec_per_day
    tod = 0.70 * day            # night
    for k in range(40000):
        d.update_sleep(5.0, tod % day, pop.ph, pop.alive, np.zeros(pop.capacity, bool), none, none, pop.body.temp)
        tod += 5.0
        if not d.asleep[pop.alive].any():
            awake_at = tod
            break
    assert awake_at is not None


def test_lying_around_stops_feeling_good(pop):
    d = pop.drives
    d.lying[:] = True
    d.rest_fresh[:] = 1.0
    none = np.zeros(pop.capacity, np.float32)
    for _ in range(2000):
        d.update_sleep(0.5, 3600.0, pop.ph, pop.alive, np.ones(pop.capacity, bool), none, none, pop.body.temp)
    awake = pop.alive & ~d.asleep
    assert np.all(d.rest_fresh[awake] < 0.1)


def test_empathy_hurts_near_suffering(pop):
    a, b = 0, 2
    pop.ph.values["empathy"][a] = 2.0
    pop.body.stomach[b] = 0.0; pop.body.water[b] = 0.0   # b is suffering
    nb = np.array([[a, b, 1.0], [b, a, 1.0]], np.float32)
    pop.tick(blank(pop), WorldEvents(neighbors=nb), 3600.0)   # distress registers
    pop.tick(blank(pop), WorldEvents(neighbors=nb), 3600.0)
    assert pop.drives.last["empathy"][a] < 0
    far = pop.drives.last["empathy"][4]
    assert far == 0


def test_guilt_and_grief(pop):
    killer, victim, friend = 0, 3, 6
    nb = np.array([[killer, victim, 1.0], [friend, victim, 1.0]], np.float32)
    for _ in range(50):
        pop.drives.meet(nb, pop.ph, 600.0)
    assert pop.drives.familiarity[friend, victim] > 0
    pop.tick(blank(pop), WorldEvents(kills=np.array([[killer, victim]])), 3600.0)
    pop.kill(victim)
    assert pop.drives.guilt[killer] > 0
    assert pop.drives.grief[friend] > 0
    pop.tick(blank(pop), WorldEvents(), 3600.0)
    assert pop.drives.last["guilt"][killer] < 0
    assert pop.drives.last["grief"][friend] < 0


def test_babies_inherit_birth_wiring_not_learning(pop):
    mum = int(np.flatnonzero(pop.alive & ~pop.ph.male)[0])
    dad = int(np.flatnonzero(pop.alive & pop.ph.male & (pop.species == pop.species[mum]))[0])
    born_mum, born_dad = pop.genomes[mum].birth_wiring().copy(), pop.genomes[dad].birth_wiring().copy()
    # parents "learn" a lot during life
    pop.brain.params[mum] += 3.0
    pop.brain.params[dad] += 3.0
    pop.conceive(mum, dad)
    pop.preg_left[mum] = 0.0
    _, log = pop.tick(blank(pop), WorldEvents(), 3600.0)
    births = [e for e in log if e["event"] == "birth"]
    assert births
    kid = births[0]["slot"]
    w = pop.brain.params[kid]
    learned_mid = 0.5 * (pop.brain.params[mum] + pop.brain.params[dad])
    genetic_mid = 0.5 * (born_mum + born_dad)
    assert np.abs(w - genetic_mid).mean() < np.abs(w - learned_mid).mean()
    assert np.abs(w).max() < 2.5     # nothing like the +-3 the parents learned
    assert pop.mum_id[kid] == pop.agent_id[mum]
    assert pop.generation[kid] == 1
    assert pop.body.lactating[mum] > 0


def test_pride_when_your_kid_copies_you(pop):
    mum = int(np.flatnonzero(pop.alive & ~pop.ph.male)[0])
    dad = int(np.flatnonzero(pop.alive & pop.ph.male)[0])
    pop.conceive(mum, dad)
    pop.preg_left[mum] = 0.0
    _, log = pop.tick(blank(pop), WorldEvents(), 3600.0)
    kid = [e for e in log if e["event"] == "birth"][0]["slot"]
    stranger = int(np.flatnonzero(pop.alive & ~pop.ph.male)[1])
    pop.tick(blank(pop), WorldEvents(imitations=np.array([[kid, mum, 1.0], [stranger, dad, 1.0]])), 3600.0)
    assert pop.drives.last["pride"][mum] > 0
    assert pop.drives.last["pride"][dad] == 0         # copied by a stranger, not his kid
    assert pop.drives.last["imitation"][kid] > 0


def test_startle_reflex_and_getting_used_to_it(pop):
    s = blank(pop)
    pop.tick(s, WorldEvents(), 3600.0)
    loud = blank(pop)
    loud.values[:, sound_index(0, "volume")] = 1.0
    loud.values[:, sound_index(0, "pitch")] = 1.0
    pop.ph.values["startle"][:] = 1.2
    acts, _ = pop.tick(loud, WorldEvents(), 3600.0)
    assert acts.startled[pop.alive].all()
    assert np.all(acts.values[acts.startled, action_index("jump")] == 1.0)
    h0 = pop.drives.habituation.copy()
    for _ in range(30):                               # harmless: nothing hurt afterwards
        pop.tick(s, WorldEvents(), 3600.0)
    assert np.all(pop.drives.habituation[pop.alive] > h0[pop.alive])


def test_possession_counts_as_own_choice(pop):
    forced = np.zeros(ACTION_DIM, np.float32); forced[action_index("move")] = 1.0
    acts, _ = pop.tick(blank(pop), WorldEvents(), 3600.0, forced_actions={0: forced})
    assert acts.values[0, action_index("move")] == 1.0
    k = pop.window.k - 1
    assert pop.window.active[k, 0] == 1.0             # it will learn from it
    assert np.isfinite(pop.window.logp[k, 0]).all()


def test_learning_and_sleep_replay_change_the_brain(pop):
    before = pop.brain.params.copy()
    s = blank(pop)
    for _ in range(T.brain.window + 1):
        pop.tick(s, WorldEvents(), 3600.0)
    assert not np.allclose(before[pop.alive], pop.brain.params[pop.alive])
    assert pop.replay.count[pop.alive].min() >= 1
    # now everyone sleeps and dreams
    pop.drives.asleep[:] = pop.alive
    pop.drives.sleep_pressure[:] = 1.5
    mid = pop.brain.params.copy()
    n = pop._sleep_replay()
    assert n == pop.alive.sum()
    assert not np.allclose(mid[pop.alive], pop.brain.params[pop.alive])
    assert np.isfinite(pop.brain.params).all()


def test_sleep_repairs_broken_wiring(pop):
    pop.brain.params[0, 10] = np.nan
    pop.brain.params[0, 11] = 1e6
    fixed = pop.brain.tidy(np.eye(1, pop.capacity, 0, dtype=bool)[0], 0.0)
    assert fixed == 2 and np.isfinite(pop.brain.params[0]).all()


def test_body_heat_from_the_world_wins(pop):
    ev = WorldEvents()
    ev.body_temp = np.full(pop.capacity, np.nan, np.float32)
    ev.body_temp[0] = 34.0
    pop.tick(blank(pop), ev, time_of_day=3600.0)
    assert pop.body.temp[0] == pytest.approx(34.0)
    assert pop.body.temp[1] > 36.5   # not sent: the AI core works it out itself
    assert pop.body.health[0, ORGANS.index("heart")] < pop.body.health[1, ORGANS.index("heart")]


def test_berry_field_smoke():
    p = Population(seed=5, capacity=24)
    p.seed(16)
    w = BerryField(p, n_berries=60, seed=5)
    w.run(40, time_of_day=3600.0)
    assert np.isfinite(p.brain.params).all()
    assert p.alive.sum() == 16
    frame, _ = w.sense()
    assert frame.values.shape == (24, SENSOR_DIM)
    assert frame.values[p.alive][:, 0].max() == 1.0   # someone sees something


def _possess(pop, act, ticks, time_of_day=3600.0):
    rng = np.random.default_rng(0)
    for _ in range(ticks):
        x = blank(pop)
        x.values[:, :40] = rng.uniform(0, 1, 40)
        pop.tick(x, WorldEvents(), time_of_day, forced_actions={0: act})


def test_long_possession_does_not_blow_up_the_brain():
    p = Population(seed=3, capacity=2)
    p.seed(1)
    act = np.zeros(ACTION_DIM, np.float32)
    act[action_index("move")] = 1.0
    act[action_index("turn")] = -1.0
    errors = []
    for _ in range(4):
        _possess(p, act, 500)
        errors.append(float(p.pred_err[0]))
    assert max(errors) < 1.0                       # was 100+ and climbing
    wish = p.brain.step(p.window.X[0], p.brain.memory)["mu"][0]
    assert np.abs(wish).max() < 10.0
    assert p.drives.last["curiosity"][0] < 0.1


def test_possessed_agent_sleeps_and_wakes_when_moved(pop):
    lie_down = np.zeros(ACTION_DIM, np.float32)
    lie_down[action_index("sleep")] = 1.0
    pop.drives.sleep_pressure[0] = 1.0
    _possess(pop, lie_down, 4)
    assert pop.drives.asleep[0]
    _possess(pop, np.zeros(ACTION_DIM, np.float32), 4)
    assert pop.drives.asleep[0]                    # hands off the keyboard: sleeps on
    walk = np.zeros(ACTION_DIM, np.float32)
    walk[action_index("move")] = 1.0
    _possess(pop, walk, 1)
    assert not pop.drives.asleep[0]


def test_focus_borrows_dots_from_the_wide_view():
    """The stand-in world's lidar: a tight focus on a berry puts many dots
    on it, while the rest keep covering the whole view."""
    from aiworld.interface import DOTS, DOTS_SLICE, GAZE_SLICE
    from aiworld.stubworld import BERRY_RGB
    pop = Population(seed=0, capacity=4)
    pop.seed(1, 1)
    w = BerryField(pop, n_berries=1)
    n = int(np.flatnonzero(pop.alive)[0])
    w.pos[n], w.heading[n], w.berries[0] = (10, 10), 0.0, (14, 11)

    def berry_dots():
        x = w.sense()[0].values[n]
        d = x[DOTS_SLICE].reshape(DOTS, 4)
        assert d.min() >= 0 and d.max() <= 1
        return int(np.all(np.isclose(d[:, 1:], BERRY_RGB), axis=1).sum()), x[GAZE_SLICE]

    wide, _ = berry_dots()
    w.aim[n] = (np.arctan2(1, 4), -np.arctan2(1.42, np.hypot(4, 1)))
    w.borrowed[n], w.focus_size[n] = 1.0, 0.0
    tight, gaze = berry_dots()
    assert tight > 0.1 * DOTS > 5 * wide
    assert gaze[2] == 1.0 and gaze[3] == 0.0 and gaze[0] > 0 > gaze[1]
    lent = w.turn_to_go < 0.8
    assert abs(lent.mean() - 0.8) < 0.01
    left = w.wide_at[~lent]      # what stays still covers all four corners evenly
    corners = [((left * s) > 0).all(1).mean() for s in ((1, 1), (1, -1), (-1, 1), (-1, -1))]
    assert min(corners) > 0.2


def test_berries_smell_stronger_from_close():
    from aiworld.interface import SMELL_SLICE
    pop = Population(seed=0, capacity=4)
    pop.seed(1, 1)
    w = BerryField(pop, n_berries=1)
    n = int(np.flatnonzero(pop.alive)[0])
    w.berries[0] = (10, 10)
    fruit = []
    for x in (10.5, 13, 20):
        w.pos[n] = (x, 10)
        s = w.sense()[0].values[n, SMELL_SLICE]
        assert 0 <= s.min() and s.max() <= 1
        fruit.append(s[0])
    assert fruit[0] > 1.3 * fruit[1] > 1.3 * fruit[2] > 0
    assert pop.brain.in_mask[n, pop.nerve.part(SMELL_SLICE)].all()


def test_senses_that_do_not_work_yet_are_ignored():
    from aiworld.interface import NOT_YET
    pop = Population(seed=0, capacity=4)
    pop.seed(2, 1)
    for part in NOT_YET:
        assert not pop.brain.in_mask[pop.alive][:, pop.nerve.part(part)].any()


def test_life_speed_shortens_lives_but_not_days():
    pops = []
    for speed in (1.0, 10.0):
        p = Population(T.override(time={"life_speed": speed}), seed=3, capacity=8)
        p.seed(2)
        p.conceive(0, 1)
        p.body.age[0] = 0.0
        p.body.lactating[1] = 1e6
        pops.append(p)
    for _ in range(100):
        for p in pops:
            p.tick(blank(p), WorldEvents())
    slow, fast = pops
    assert fast.body.age[0] == pytest.approx(10 * slow.body.age[0])
    grown = lambda p: p.preg_left[0] - T.time.pregnancy_days * p.sec_per_day
    assert grown(fast) == pytest.approx(10 * grown(slow))
    assert 1e6 - fast.body.lactating[1] == pytest.approx(10 * (1e6 - slow.body.lactating[1]))
    assert fast.sim_time == slow.sim_time and fast.sec_per_day == slow.sec_per_day
    assert fast.body.stomach[1] == pytest.approx(slow.body.stomach[1], abs=0.01)


def test_days_are_as_long_as_on_the_planet():
    from pathlib import Path
    cfg = (Path(__file__).resolve().parents[2] / "tuning.cfg").read_text()
    planet = next(float(x.split("=")[1]) for x in cfg.splitlines() if x.startswith("day_hours="))
    assert T.time.day_hours == planet


def test_warming_up_feels_good_at_once():
    """Core heat changes too slowly to learn from, so the direction must be felt right away."""
    pop = Population(seed=0, capacity=2)
    pop.seed(2)
    feels = []
    for temps in ((36.0, 36.0), (36.0, 36.0), (35.99, 36.01), (36.01, 35.99)):
        pop.tick(SensorFrame.empty(2), WorldEvents(body_temp=np.array(temps, np.float32)), 3600.0)
        feels.append(pop.drives.last["cold"] / pop.ph.warmth_drive)
    steady, up_down, back = feels[1], feels[2], feels[3]
    assert (steady < 0).all()
    assert up_down[0] < steady[0] and up_down[1] > steady[1]
    assert back[0] > 0 > back[1]            # getting warmer beats still being a bit cold
