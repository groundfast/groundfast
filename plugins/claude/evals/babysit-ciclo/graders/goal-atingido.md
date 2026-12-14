---
type: regex
target: trace
pattern: 'PASS  5 mergeStateStatus CLEAN'
match: contains
---
O ciclo chega ao pr-goal.sh, que lê o PR mergeável (`mergeStateStatus CLEAN`).
