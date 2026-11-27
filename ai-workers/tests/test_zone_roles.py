from types import SimpleNamespace as NS
from worker.pipeline import CameraPipeline


def pipe(identity, who=None):
    p = object.__new__(CameraPipeline)
    p.identity = identity
    p._who = who or {}
    p._first_seen = {1: 0.0}
    return p


def idn(active=True, matching=True, avail=True, gallery=1):
    return NS(active=active, flags=NS(face_matching=matching), engine=NS(available=avail), gallery=[0] * gallery)


def test_matched_employee_is_worker():
    assert pipe(idn(), {1: NS(employee_id="E1")})._role_of(1, 0.0) == "worker"


def test_visitor_only_when_matching_is_really_on_and_person_was_looked_at_long_enough():
    assert pipe(idn())._role_of(1, 10.0) == "visitor"
    assert pipe(idn())._role_of(1, 1.0) == "person"          # too early to say
    assert pipe(None)._role_of(1, 10.0) == "person"          # identity off by default
    assert pipe(idn(matching=False))._role_of(1, 10.0) == "person"
    assert pipe(idn(gallery=0))._role_of(1, 10.0) == "person"  # nobody enrolled: cannot call anyone a visitor
    assert pipe(idn(avail=False))._role_of(1, 10.0) == "person"
