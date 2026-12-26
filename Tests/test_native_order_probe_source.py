from pathlib import Path
import sys
root = Path(__file__).resolve().parents[1]
source = (root / 'Messages/MacOS-11+/BlueBubblesHelper/BlueBubblesHelper.m').read_text()
assert 'BBRunNativeOrderProbe();' in source, 'RED: live-source helper has no opt-in native-order snapshot hook'
probe = (root / 'Messages/MacOS-11+/BlueBubblesHelper/BBNativeOrderProbe.inc').read_text()
for banned in ['sendMessage:', 'messagesBySeparatingRichLinks', 'markAllMessagesAsRead', 'loadMessagesBefore', 'loadMessagesUpTo', 'setLocalUserIsTyping']:
    assert banned not in probe, 'unexpected state-changing selector: ' + banned
assert 'NSTemporaryDirectory()' in probe
assert 'remaining == 0' in probe and '8 * NSEC_PER_SEC' in probe
assert '@0600' in probe and '!= 0600' in probe
assert 'strchr("qQiIBcC"' in probe
print('native-order diagnostic source contract passed')
