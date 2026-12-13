; id: clampedGrailDimensions
; claim: formal contract and trap-freedom proof for ReachabilityIndex.clampedGrailDimensions(_:)
; expect: unsat unsat
(set-logic QF_BV)
(declare-const |dimensions| (_ BitVec 64))

; obligation: clampedGrailDimensions_ensures_1 (postcondition `result >= 1` holds on all exit paths)
(push)
(assert (or (and (bvslt |dimensions| (_ bv1 64)) (not (bvsge (_ bv1 64) (_ bv1 64)))) (and (and (not (bvslt |dimensions| (_ bv1 64))) (bvsgt |dimensions| (_ bv8 64))) (not (bvsge (_ bv8 64) (_ bv1 64)))) (and (and (not (bvslt |dimensions| (_ bv1 64))) (not (bvsgt |dimensions| (_ bv8 64)))) (not (bvsge |dimensions| (_ bv1 64))))))
(check-sat)
(pop)

; obligation: clampedGrailDimensions_ensures_2 (postcondition `result <= 8` holds on all exit paths)
(push)
(assert (or (and (bvslt |dimensions| (_ bv1 64)) (not (bvsle (_ bv1 64) (_ bv8 64)))) (and (and (not (bvslt |dimensions| (_ bv1 64))) (bvsgt |dimensions| (_ bv8 64))) (not (bvsle (_ bv8 64) (_ bv8 64)))) (and (and (not (bvslt |dimensions| (_ bv1 64))) (not (bvsgt |dimensions| (_ bv8 64)))) (not (bvsle |dimensions| (_ bv8 64))))))
(check-sat)
(pop)
