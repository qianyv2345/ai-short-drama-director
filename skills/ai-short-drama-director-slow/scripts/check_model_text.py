"""Check a paste-only model prompt for studio wrappers and optional literal dialogue."""
import argparse
import json
from pathlib import Path
import re
import sys


def validate(payload, contract=None):
    errors = []
    if not payload.strip():
        errors.append('empty prompt')
    if contract is not None:
        lines = contract['utterances']
        if not isinstance(contract.get('dialogue_free'), bool) or not isinstance(lines, list):
            raise ValueError('expected a dialogue contract')
        if contract['dialogue_free'] != (not lines):
            raise ValueError('dialogue flag disagrees with source')
        wanted = [row['text'] for row in lines]
        if any(not isinstance(line, str) or not line.strip() for line in wanted):
            raise ValueError('empty source dialogue')
        quoted = [next(filter(None, item)) for item in
                  re.findall(r'「([^」]+)」|“([^”]+)”|"([^"]+)"', payload)]
        # This optional mode is for native prompts with explicitly quoted spoken lines.
        # A quoted prop label or an unquoted native dialogue needs a reader.
        observed = [value for value in quoted if value in wanted]
        if observed != wanted:
            errors.append('quoted source dialogue missing, repeated, or out of order')
    if re.search(r'(?m)^\s*(?:```|##\s*\d+-S\d+|提示词编号[：:]|【(?:人物|镜头时间轴|连续性限制)】|\*\*\d+(?:\.5)?[-–]\d+(?:\.5)?秒｜)', payload):
        errors.append('studio wrapper in paste-only payload')
    return errors


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('prompt', type=Path)
    parser.add_argument('--dialogue', type=Path)
    args = parser.parse_args()
    try:
        contract = json.loads(args.dialogue.read_text('utf-8-sig')) if args.dialogue else None
        errors = validate(args.prompt.read_text('utf-8-sig'), contract)
    except (OSError, KeyError, TypeError, ValueError) as error:
        errors = [str(error)]
    print(json.dumps({'status':'FAIL' if errors else 'PASS', 'errors':errors,
                      'scope':'text wrapper and supplied literal lines only'}, ensure_ascii=False))
    return int(bool(errors))


if __name__ == '__main__':
    sys.exit(main())
