; id: exceedsSyntaxDepthLimit
; claim: formal contract and trap-freedom proof for SyntaxDepth.exceedsSyntaxDepthLimit(depth:limit:)
; expect: sat unsat
(set-logic QF_BV)
(declare-const |depth| (_ BitVec 64))
(declare-const |limit| (_ BitVec 64))

; obligation: exceedsSyntaxDepthLimit_non_vacuity (preconditions of `SyntaxDepth.exceedsSyntaxDepthLimit(depth:limit:)` are satisfiable (non-vacuous))
(push)
(assert (and (bvsge |depth| (_ bv1 64)) (bvsge |limit| (_ bv0 64))))
(check-sat)
(pop)

; obligation: exceedsSyntaxDepthLimit_ensures_1 (postcondition `implies(!result, depth <= limit)` holds on all exit paths)
(push)
(assert (and (and (bvsge |depth| (_ bv1 64)) (bvsge |limit| (_ bv0 64))) (not (=> (not (bvsgt |depth| |limit|)) (bvsle |depth| |limit|)))))
(check-sat)
(pop)
