"""Free drawing (board, box, ellipse, line, draw, text): grammar, the brain's
memory of the drawing, and Live. Mirror of SketchTests.swift."""
import asyncio

import pytest

from freefall.brain.prompt import build_context, system_prompt
from freefall.commands import (
    GUIDE_VERBS, MUTATING, NORM1000, SKETCH_VERBS, Command, Rejected, describe_sketch, parse_all, parse_line,
)
from freefall.providers.fake import FakeProvider
from freefall.types import Frame

from test_elements import H, W, client
from test_live import drawing_agent
from test_server import send, until


def test_grammar():
    p = parse_line('box 10 20 100 50 "Web\\nserver" Blue fill', width=1000, height=500)
    assert p.args == {"v": [10, 20, 100, 50], "text": "Web\nserver", "color": "blue", "opts": ["fill"]}
    assert parse_line("rect 10, 20, 100, 50 grey").verb == "box"
    assert parse_line("ink line 1 2 30 40 arrow").args["opts"] == ["arrow"]
    tip = parse_line('tooltip 10 20 "Oui, je t\'entends."')
    assert tip.verb == "tooltip" and tip.args["v"] == [10, 20] and tip.args["text"] == "Oui, je t'entends."
    poly = parse_line("polygon 10 10 100 10 50 80 red fill")
    assert poly.verb == "polygon" and poly.args["v"] == [10, 10, 100, 10, 50, 80] and poly.args["opts"] == ["fill"]
    assert "polygon" in system_prompt(sketch=True)
    assert parse_line('text 5 6 "it\'s \\"5: ok\\"" large').args["text"] == 'it\'s "5: ok"'
    for prose in ("Draw a cat", "text me later", "box it up", "line by line", "polygon soup"):
        assert parse_line(prose) is None, prose
    for line, why in [("draw 1 2 3", "2-64 points"), ("polygon 1 1 3 3", "3-64 points"),
                      ("polygon 1 1 3 3 5 5 pink", "unknown polygon option"),
                      ("polygon" + " 1 2" * 65, "3-64 points"),
                      ("box 1 1 5 5 pink", "unknown box option"), ("text 5 5", "needs X Y"),
                      ("tooltip 5 5", "needs X Y"), ("tooltip 5 5 pink", "unknown tooltip option"),
                      ("line 1 1 1 1", "two different"), ("box 1 1 0 5", "positive W H"), ("line 1 1 5000 5", "outside"),
                      ('line 1 1 5 5 "x"', "takes no text"), ("board 1 1 5 5 red", "unknown board option"),
                      ("draw" + " 1 2" * 65, "2-64 points")]:
        bad = parse_line(line, width=1000, height=500)
        assert isinstance(bad, Rejected) and why in bad.reason, (line, bad)
    assert SKETCH_VERBS <= GUIDE_VERBS and not SKETCH_VERBS & MUTATING


def test_grid_lines_become_pixels_and_back():
    (p,) = parse_all('box 100 100 300 200 "A" fill\n', width=1280, height=800, space=NORM1000)
    assert p.raw == 'box 128 80 384 160 "A" fill' and parse_line(p.raw).args == p.args
    assert describe_sketch(p, (1280, 800), (1000, 1000)) == 'box 100 100 300 200 "A" fill'
    (poly,) = parse_all('polygon 100 100 500 100 300 400 red fill\n', width=1280, height=800, space=NORM1000)
    assert poly.raw == 'polygon 128 80 640 80 384 320 red fill'


def test_prompt_and_context():
    assert "board X Y W H" not in system_prompt(show=True)
    for guide in (True, False):
        assert "board X Y W H" in system_prompt(guide=guide, sketch=True)
    grid = system_prompt(NORM1000, sketch=True)
    assert "25 high on the grid" in grid and "8 px wide" not in grid
    assert "never covering the whole screen" in grid and "no board" in grid
    assert "do not label the parts" in system_prompt(sketch=True)
    ctx = build_context(task="add", frame=Frame(b"", W, H, 0), turn=1, max_turns=3, held="none", confirmed=[], feedback=[],
                        drawing=["box 1 1 5 5"])
    assert "box 1 1 5 5" in ctx


def run_session(monkeypatch, script, body, mode="background"):
    planner = FakeProvider(script=script)
    monkeypatch.setattr("freefall.server.session.get_provider", lambda *_: planner)

    async def ack(ws, n):
        lines = []
        for _ in range(n):
            c = (await until(ws, "computer.commands"))["cmds"][0]
            lines.append(c["line"])
            await send(ws, "computer.command.results", results=[dict(cmd_id=c["cmd_id"], at=1, ok=True)])
        return lines

    async def run():
        async with client(mode=mode, modes=["dry-run", "background", "guide"], decider="fake") as (ws, s):
            s.capabilities.add("sketch")
            await body(ws, s, planner, lambda n: ack(ws, n))

    asyncio.run(run())


DRAWING = 'board 0 0 100 80\nbox 10 10 30 20 "A"\ndone "drew"\n'


@pytest.mark.parametrize("mode", ["background", "guide"])
def test_a_follow_up_sees_the_drawing_until_the_user_wipes_it(monkeypatch, mode):
    async def body(ws, s, planner, ack):
        await send(ws, "input.text.append", text="draw a diagram")
        assert (await ack(3))[:2] == ["board 0 0 100 80", 'box 10 10 30 20 "A"']
        await until(ws, "task.updated", state="done")
        assert len(s.sketch) == 2
        await asyncio.wait_for(s.job, 2)  # "done" is published just before the task lets go
        await send(ws, "input.text.append", text="add an arrow")
        assert "line 40 20 60 20 arrow" in await ack(2)
        await until(ws, "task.updated", state="done")
        assert 'box 10 10 30 20 "A"' in planner.calls[1]["messages"][1].content
        await send(ws, "client.state", held=[], pointer=dict(x=0, y=0), drawing=0)
        await asyncio.sleep(0.05)
        assert s.sketch == []

    run_session(monkeypatch, [DRAWING, 'line 40 20 60 20 arrow\ndone "added"\n'], body, mode)


def test_a_new_task_that_acts_clears_the_old_drawing(monkeypatch):
    async def body(ws, s, planner, ack):
        await send(ws, "input.text.append", text="draw a diagram")
        await ack(3)
        await until(ws, "task.updated", state="done")
        work = asyncio.create_task(s.call("act", lines=["scroll 10 10 0 40"]))
        s.current = "other"
        assert (await until(ws, "ink.draw"))["shape"] == "clear"
        await ack(1)
        await work
        assert s.sketch == []

    run_session(monkeypatch, [DRAWING], body)


def test_old_clients_are_not_offered_drawing():
    async def run():
        async with client(modes=["dry-run", "background", "guide"]) as (ws, s):
            assert s.can_show and not s.can_sketch and not s.brain().cfg.sketch
            s.capabilities.add("sketch")
            assert s.brain().cfg.sketch

    asyncio.run(run())


def test_free_drawing_in_a_mode_that_does_not_list_guide():
    async def run():
        async with client(mode="background", modes=["dry-run", "background"]) as (ws, s):
            s.capabilities.add("sketch")
            assert s.can_show and s.can_sketch and s.brain().cfg.sketch

    asyncio.run(run())


def test_live_draws_on_the_grid():
    agent, sent = drawing_agent()
    out = asyncio.run(agent.tool_act(['board 100 100 800 800', 'box 200 200 200 100 "Error page" red', "ink line 400 250 600 250 arrow"]))
    assert out["ok"], out
    assert sent[0] == "board 128 83 1024 665" and sent[1] == 'box 256 166 256 83 "Error page" red'
    assert sent[2] == "line 512 207 768 207 arrow"
    assert all(isinstance(parse_line(line, width=1280, height=831), Command) for line in sent)
    assert not asyncio.run(agent.tool_act(["box 1 1 5 5 pink"]))["ok"]
