; id: bitmapWordIndex
; claim: formal contract and trap-freedom proof for ParallelGraphMath.bitmapWordIndex(_:)
; expect: sat unsat unsat unsat
(set-logic QF_BV)
(declare-const |bitIndex| (_ BitVec 64))

; obligation: bitmapWordIndex_non_vacuity (preconditions of `ParallelGraphMath.bitmapWordIndex(_:)` are satisfiable (non-vacuous))
(push)
(assert (bvsge |bitIndex| (_ bv0 64)))
(check-sat)
(pop)

; obligation: bitmapWordIndex_trap-freedom_1 (checked `/` has non-zero divisor and no MIN / -1 overflow)
(push)
(assert (and (bvsge |bitIndex| (_ bv0 64)) (not (and (not (= (_ bv64 64) (_ bv0 64))) (not (and (= |bitIndex| #x8000000000000000) (= (_ bv64 64) (bvneg (_ bv1 64)))))))))
(check-sat)
(pop)

; obligation: bitmapWordIndex_ensures_1 (postcondition `result >= 0` holds on all exit paths)
(push)
(assert (and (bvsge |bitIndex| (_ bv0 64)) (not (bvsge (bvsdiv |bitIndex| (_ bv64 64)) (_ bv0 64)))))
(check-sat)
(pop)

; obligation: bitmapWordIndex_ensures_2 (postcondition `result * 64 <= bitIndex` holds on all exit paths)
(push)
(assert (and (bvsge |bitIndex| (_ bv0 64)) (not (bvsle (bvmul (bvsdiv |bitIndex| (_ bv64 64)) (_ bv64 64)) |bitIndex|))))
(check-sat)
(pop)
