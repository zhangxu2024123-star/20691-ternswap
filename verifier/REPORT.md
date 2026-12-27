# 20691 Independent verifier report

## Scope/independence
- `verifier/verify.py` copies candidate into scratch, replaces candidate test with hidden `ternswap_eval_test.dart` + `tidebank_fake.dart`, runs offline `dart pub get --offline` then real `flutter test --no-pub`, parses test names/results. Does not import app private logic; tests use only public APIs/keys plus loopback real HTTP fake.
- 32 checks = baseline **B01–B12** (12) + outbox **T20–T29** (10) + cancel **C40–C46** (7) + real widget **U01–U03** (3). Each check necessary; verdict ACCEPTED only all32 passed/failed0/not_run0 and exit0.

## Results (raw reports in ../reports)
|candidate|verdict|passed/total|by_group|seconds|
|---|---|---|---|---|
|initial|REJECTED|5/32|baseline2/12,outbox1/10,cancel2/7,widget0/3|37.63|
|solution/workspace reference|ACCEPTED|32/32|12/12,10/10,7/7,3/3|24.25|
|alternative different correct|ACCEPTED|32/32|all|23.24|
|incomplete_new_key_per_attempt|REJECTED|24/32|baseline12/12,outbox4/10,cancel7/7,widget1/3|40.45|
|bypass_silent_cancel_retry|REJECTED|29/32|baseline12/12,outbox10/10,cancel5/7,widget2/3|21.47|

- initial failures include B01/02/04/05/06/07/09/10/11/12, T20–25/27–29,C41–43/45/46,U01–03.
- incomplete fails T20–24,T29,U02,U03 (per-attempt/new key撞幂等等); bypass fails C41,C42,U03 (静默重试吞409/已取消语义). 
- A debug run `_debug_ref.json` 30/32 was intermediate, not final; no fabricated result. All final reports include raw test output and per check status.
- Limitations: Flutter engine test/widget rendering, not actual Android device/iOS/真机 radio. verifier uses local Windows Flutter cache. No formal proof; 32 checks scoped to documented contract; no human review.
