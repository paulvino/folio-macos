"""Public channel policy, checked before compilation and before feed signing."""
import plistlib
from pathlib import Path
import re
import sys


def channel(mode, build):
    config = plistlib.loads((Path(__file__).resolve().parent.parent/'Release.plist').read_bytes())
    production, beta = config['Updates'], config['Beta']
    previous = production['HighestBuild']
    if (type(previous) is not int or previous < 15 or
            not re.fullmatch('[1-9][0-9]{0,17}', build) or int(build) <= previous):
        sys.exit('Expected a newer build')
    if mode == 'beta':
        selected = beta
        if beta['RightsApproved'] is not True:
            sys.exit('Unconfirmed beta rights')
    elif mode == 'release':
        selected = production
    else:
        sys.exit('Unknown public channel')
    if (selected['QAApproved'] is not True or
            not re.fullmatch(r'[A-Za-z0-9-]+/[A-Za-z0-9_.-]+', selected['Repository']) or
            selected['Repository'].split('/')[1] in ('.','..') or
            not re.fullmatch('[A-Za-z0-9+/]{43}=', selected['PublicKey']) or
            not re.fullmatch('B[A-Za-z0-9+/]{86}=', selected['ArchitectureKey'])):
        sys.exit('Invalid or unapproved channel')
    if (production['Repository'].lower() == beta['Repository'].lower() or
            any(production[k] == beta[k] for k in ('PublicKey','ArchitectureKey'))):
        sys.exit('Channels must use separate repositories and keys')
    return selected


if __name__ == '__main__':
    channel(*sys.argv[1:])
