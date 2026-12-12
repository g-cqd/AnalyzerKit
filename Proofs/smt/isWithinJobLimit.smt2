; id: isWithinJobLimit
; claim: formal contract and trap-freedom proof for JobLimits.isWithinJobLimit(used:limit:)
; expect: sat unsat unsat
(set-logic QF_BV)
(declare-const |used| (_ BitVec 64))
(declare-const |limit| (_ BitVec 64))

; obligation: isWithinJobLimit_non_vacuity (preconditions of `JobLimits.isWithinJobLimit(used:limit:)` are satisfiable (non-vacuous))
(push)
(assert (and (bvsge |used| (_ bv0 64)) (bvsge |limit| (_ bv0 64))))
(check-sat)
(pop)

; obligation: isWithinJobLimit_ensures_1 (postcondition `implies(limit == 0, result)` holds on all exit paths)
(push)
(assert (and (and (bvsge |used| (_ bv0 64)) (bvsge |limit| (_ bv0 64))) (not (=> (= |limit| (_ bv0 64)) (or (= |limit| (_ bv0 64)) (bvsle |used| |limit|))))))
(check-sat)
(pop)

; obligation: isWithinJobLimit_ensures_2 (postcondition `implies(limit > 0 && used > limit, !result)` holds on all exit paths)
(push)
(assert (and (and (bvsge |used| (_ bv0 64)) (bvsge |limit| (_ bv0 64))) (not (=> (and (bvsgt |limit| (_ bv0 64)) (bvsgt |used| |limit|)) (not (or (= |limit| (_ bv0 64)) (bvsle |used| |limit|)))))))
(check-sat)
(pop)
