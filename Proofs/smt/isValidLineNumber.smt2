; id: isValidLineNumber
; claim: formal contract and trap-freedom proof for LineIndex.isValidLineNumber(_:lineCount:)
; expect: sat unsat
(set-logic QF_BV)
(declare-const |line| (_ BitVec 64))
(declare-const |lineCount| (_ BitVec 64))

; obligation: isValidLineNumber_non_vacuity (preconditions of `LineIndex.isValidLineNumber(_:lineCount:)` are satisfiable (non-vacuous))
(push)
(assert (bvsge |lineCount| (_ bv1 64)))
(check-sat)
(pop)

; obligation: isValidLineNumber_ensures_1 (postcondition `implies(result, line >= 1 && line <= lineCount)` holds on all exit paths)
(push)
(assert (and (bvsge |lineCount| (_ bv1 64)) (not (=> (and (bvsge |line| (_ bv1 64)) (bvsle |line| |lineCount|)) (and (bvsge |line| (_ bv1 64)) (bvsle |line| |lineCount|))))))
(check-sat)
(pop)
