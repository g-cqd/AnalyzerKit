; id: bitmapBitOffset
; claim: formal contract and trap-freedom proof for ParallelGraphMath.bitmapBitOffset(_:)
; expect: sat unsat unsat
(set-logic QF_BV)
(declare-const |bitIndex| (_ BitVec 64))

; obligation: bitmapBitOffset_non_vacuity (preconditions of `ParallelGraphMath.bitmapBitOffset(_:)` are satisfiable (non-vacuous))
(push)
(assert (bvsge |bitIndex| (_ bv0 64)))
(check-sat)
(pop)

; obligation: bitmapBitOffset_ensures_1 (postcondition `result >= 0` holds on all exit paths)
(push)
(assert (and (bvsge |bitIndex| (_ bv0 64)) (not (bvsge (bvand |bitIndex| (_ bv63 64)) (_ bv0 64)))))
(check-sat)
(pop)

; obligation: bitmapBitOffset_ensures_2 (postcondition `result < 64` holds on all exit paths)
(push)
(assert (and (bvsge |bitIndex| (_ bv0 64)) (not (bvslt (bvand |bitIndex| (_ bv63 64)) (_ bv64 64)))))
(check-sat)
(pop)
