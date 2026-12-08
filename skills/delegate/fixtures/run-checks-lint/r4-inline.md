# Lint fixture

## Done means

| Done means | Proves | Check |
|---|---|---|
| Node | a | `node -e "console.log(1)"` |
| Eval | b | `node --eval "1"` |
| Py | c | `python -c "print(1)"` |
| Py3 | d | `python3 -c "print(1)"` |
| Perl | e | `perl -e "print 1"` |
| Ruby | f | `ruby -e "puts 1"` |
| Heredoc | g | `cat <<EOF` |
| Script file | h | `node scripts/check.js` |

## Status
