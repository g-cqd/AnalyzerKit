; id: oReachPositiveCut
; claim: formal contract and trap-freedom proof for ReachabilityIndex.oReachPositiveCut(hubOut:hubIn:)
; expect: unsat
(set-logic QF_BV)
(declare-const |hubOut| (_ BitVec 64))
(declare-const |hubIn| (_ BitVec 64))

; obligation: oReachPositiveCut_ensures_1 (postcondition `result == ((hubOut & hubIn) != 0)` holds on all exit paths)
(push)
(assert (and true (not (= (not (= (bvand |hubOut| |hubIn|) (_ bv0 64))) (not (= (bvand |hubOut| |hubIn|) (_ bv0 64)))))))
(check-sat)
(pop)
