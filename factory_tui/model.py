"""Factory TUI data model: no UI, no I/O; titles and reasons are untrusted data."""
from __future__ import annotations

from dataclasses import dataclass, field, fields
from typing import Any

IN_FLIGHT = ("factory:building", "factory:gate", "factory:review", "factory:merge")
SECTION_NAMES = ("In flight", "Needs you", "Blocked", "Pull requests", "Recent activity")


@dataclass(frozen=True)
class Lane:
    name: str
    state: str = "idle"  # idle | building | paused
    building: int = 0


@dataclass(frozen=True)
class Issue:
    repo: str
    number: int
    title: str
    labels: tuple = ()
    blocked_reason: str = ""
    escalated: bool = False
    awaiting_approval: bool = False  # protected build waiting on the maintainer


@dataclass(frozen=True)
class PR:
    repo: str
    number: int
    title: str
    checks: str = "pending"  # green | red | pending
    review_verdict: str = ""  # PASS | FIX | ESCALATE | "" (none on head)
    unresolved_threads: int = 0
    gate: str = ""
    protected: bool = False


@dataclass(frozen=True)
class Budget:
    runs_today: int = 0
    runs_week: int = 0
    limit_today: int = 0
    limit_week: int = 0


@dataclass(frozen=True)
class Snapshot:
    refreshed: str = ""
    lanes: tuple = ()
    issues: tuple = ()
    prs: tuple = ()
    budget: Budget = field(default_factory=Budget)
    log: tuple = ()


def _build(cls, data: dict) -> Any:
    names = {f.name for f in fields(cls)}
    return cls(**{k: (tuple(v) if isinstance(v, list) else v) for k, v in data.items() if k in names})


def from_dict(data: dict) -> Snapshot:
    return Snapshot(
        refreshed=data.get("refreshed", ""),
        lanes=tuple(_build(Lane, x) for x in data.get("lanes", [])),
        issues=tuple(_build(Issue, x) for x in data.get("issues", [])),
        prs=tuple(_build(PR, x) for x in data.get("prs", [])),
        budget=_build(Budget, data.get("budget", {})),
        log=tuple(data.get("log", [])),
    )


def _ref(item) -> str:
    return f"{item.repo}#{item.number}"


def header(s: Snapshot) -> str:
    lanes = []
    for lane in s.lanes:
        if lane.state == "building":
            text = f"building {lane.building}"
        elif lane.state == "paused":
            text = "paused on a usage limit"
        else:
            text = "idle"
        lanes.append(f"{lane.name}: {text}")
    b = s.budget
    return (
        " | ".join(lanes)
        + f" | runs today {b.runs_today}/{b.limit_today}, week {b.runs_week}/{b.limit_week}"
        + f" | refreshed {s.refreshed}"
    )


def sections(s: Snapshot) -> dict:
    flight = [f"{_ref(i)} {i.title}" for i in s.issues if set(i.labels) & set(IN_FLIGHT)]
    needs = [f"{_ref(i)} escalated: {i.title}" for i in s.issues if i.escalated]
    needs += [f"{_ref(i)} protected build awaiting approval: {i.title}"
              for i in s.issues if i.awaiting_approval]
    needs += [f"{_ref(p)} ready for you: {p.title}" for p in s.prs
              if p.protected and p.review_verdict == "PASS" and p.checks == "green"]
    blocked = [f"{_ref(i)} {i.title}: {i.blocked_reason}"
               for i in s.issues if "factory:blocked" in i.labels]
    prs = [f"{_ref(p)} {p.title} [checks {p.checks}, review {p.review_verdict or 'none'}, "
           f"{p.unresolved_threads} unresolved, gate {p.gate or 'n/a'}]" for p in s.prs]
    return dict(zip(SECTION_NAMES, (flight, needs, blocked, prs, list(s.log))))
