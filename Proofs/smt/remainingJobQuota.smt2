; id: remainingJobQuota
; claim: formal contract and trap-freedom proof for JobLimits.remainingJobQuota(used:limit:)
; expect: sat unsat unsat unsat unsat
(set-logic QF_BV)
(declare-const |used| (_ BitVec 64))
(declare-const |limit| (_ BitVec 64))

; obligation: remainingJobQuota_non_vacuity (preconditions of `JobLimits.remainingJobQuota(used:limit:)` are satisfiable (non-vacuous))
(push)
(assert (and (bvsge |used| (_ bv0 64)) (bvsge |limit| (_ bv0 64))))
(check-sat)
(pop)

; obligation: remainingJobQuota_trap-freedom_1 (checked `-` does not overflow)
(push)
(assert (and (and (and (bvsge |used| (_ bv0 64)) (bvsge |limit| (_ bv0 64))) (bvsle |used| |limit|)) (not (= (bvsub ((_ sign_extend 1) |limit|) ((_ sign_extend 1) |used|)) ((_ sign_extend 1) ((_ extract 63 0) (bvsub ((_ sign_extend 1) |limit|) ((_ sign_extend 1) |used|))))))))
(check-sat)
(pop)

; obligation: remainingJobQuota_ensures_1 (postcondition `result >= 0` holds on all exit paths)
(push)
(assert (and (and (bvsge |used| (_ bv0 64)) (bvsge |limit| (_ bv0 64))) (not (bvsge (ite (bvsle |used| |limit|) (bvsub |limit| |used|) (_ bv0 64)) (_ bv0 64)))))
(check-sat)
(pop)

; obligation: remainingJobQuota_ensures_2 (postcondition `result <= limit` holds on all exit paths)
(push)
(assert (and (and (bvsge |used| (_ bv0 64)) (bvsge |limit| (_ bv0 64))) (not (bvsle (ite (bvsle |used| |limit|) (bvsub |limit| |used|) (_ bv0 64)) |limit|))))
(check-sat)
(pop)

; obligation: remainingJobQuota_ensures_3 (postcondition `implies(used <= limit, used + result == limit)` holds on all exit paths)
(push)
(assert (and (and (bvsge |used| (_ bv0 64)) (bvsge |limit| (_ bv0 64))) (not (=> (bvsle |used| |limit|) (= (bvadd |used| (ite (bvsle |used| |limit|) (bvsub |limit| |used|) (_ bv0 64))) |limit|)))))
(check-sat)
(pop)
