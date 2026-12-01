import argparse
import json
from pathlib import Path
import sys


CHANGES = {
    'continuous': set(), 'insert': set(),
    'movement': {'blocking', 'gaze', 'action', 'prop'},
    'reaxis': {'screen', 'axis', 'gaze'},
    'ellipsis': {'blocking', 'screen', 'axis', 'gaze', 'action', 'prop', 'place'},
    'new_scene': {'blocking', 'screen', 'axis', 'gaze', 'action', 'prop', 'place'},
}
FIELDS = set.union(*CHANGES.values())


def require(condition, message):
    if not condition:
        raise ValueError(message)


def text_value(value):
    return isinstance(value, str) and bool(value.strip())


def cue_in(cue, excerpt):
    return text_value(cue) and cue in excerpt


def check_pair(left, right, cut):
    require(isinstance(cut, dict), 'CUT_SCHEMA')
    require([left['id'], right['id']] == [cut.get('from'), cut.get('to')], 'CUT_ORDER')
    mode = cut.get('mode')
    require(isinstance(mode, str) and mode in CHANGES, 'CUT_MODE')
    checks = cut.get('checks')
    require(isinstance(checks, list) and checks, 'NO_CHECKS')
    changed, unknown, fields = set(), set(), set()
    for check in checks:
        require(isinstance(check, dict), 'CHECK_SCHEMA')
        field = check.get('field')
        require(isinstance(field, str) and field in FIELDS and field not in fields, 'FIELD')
        fields.add(field)
        values = []
        for side, shot in [('out', left), ('in', right)]:
            entry = check.get(side)
            require(isinstance(entry, list) and len(entry) == 2, 'VALUE_AND_CUE')
            value, cue = entry
            if value is None:
                require(text_value(cue), 'UNKNOWN_REASON'); unknown.add(field)
            else:
                require(text_value(value) and cue_in(cue, shot['excerpt']), 'MISSING_SHOT_CUE')
            values.append(value)
        if None not in values and values[0] != values[1]:
            changed.add(field)
    bridge = cut.get('bridge')
    if changed or mode in {'reaxis', 'ellipsis', 'new_scene'} or bridge is not None:
        require(isinstance(bridge, dict), 'MISSING_BRIDGE')
        side = bridge.get('side')
        require(side in ('out', 'in'), 'BRIDGE_SIDE')
        require(cue_in(bridge.get('cue'), (left if side == 'out' else right)['excerpt']), 'BRIDGE_NOT_IN_SHOT')
        applies = bridge.get('changes')
        require(isinstance(applies, list) and all(text_value(value) for value in applies), 'BRIDGE_FIELDS')
        require(len(set(applies)) == len(applies) and set(applies) == changed and changed <= CHANGES[mode], 'UNEXPLAINED_CHANGE')
    return sorted(unknown)


def audit(prompt, plan):
    require(isinstance(plan, dict), 'PLAN_SCHEMA')
    shots, cuts = plan.get('shots'), plan.get('cuts')
    require(isinstance(shots, list) and len(shots) >= 2 and isinstance(cuts, list), 'PLAN_SCHEMA')
    require(len(cuts) == len(shots) - 1, 'EDGE_COVERAGE')
    end, identities = 0, set()
    for shot in shots:
        require(isinstance(shot, dict) and text_value(shot.get('id')) and text_value(shot.get('excerpt')), 'SHOT_SCHEMA')
        identity, excerpt = shot['id'], shot['excerpt']
        require(identity not in identities, 'DUPLICATE_SHOT')
        index = prompt.find(excerpt)
        require(index >= end and prompt.find(excerpt, index + 1) < 0, 'SHOT_MISSING_AMBIGUOUS_OR_OUT_OF_ORDER')
        identities.add(identity); end = index + len(excerpt)
    results = []
    for left, right, cut in zip(shots, shots[1:], cuts):
        try:
            unknown = check_pair(left, right, cut)
            results.append({'from': left['id'], 'to': right['id'], 'status': 'REVIEW' if unknown else 'PASS', 'unknown': unknown})
        except ValueError as error:
            results.append({'from': left['id'], 'to': right['id'], 'status': 'FAIL', 'reason': str(error)})
    status = next((value for value in ('FAIL', 'REVIEW') if any(row['status'] == value for row in results)), 'PASS')
    return {'status': status, 'scope': 'declared text edges only', 'edges': results}


def main():
    parser = argparse.ArgumentParser(description='核对作者标注的镜间状态与实际提示词短句，不分析视频。')
    parser.add_argument('prompt', type=Path); parser.add_argument('plan', type=Path)
    options = parser.parse_args()
    try:
        result = audit(options.prompt.read_text('utf-8-sig'), json.loads(options.plan.read_text('utf-8-sig')))
    except (ValueError, OSError) as error:
        result = {'status': 'FAIL', 'reason': str(error)}
    print(json.dumps(result, ensure_ascii=True))
    return {'PASS': 0, 'FAIL': 1, 'REVIEW': 2}[result['status']]


if __name__ == '__main__':
    sys.exit(main())
