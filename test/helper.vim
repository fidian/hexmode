" Functions for the tests in test/cases. Writes the results to the file "out".
let g:results = []

function! Result(line)
    call add(g:results, a:line)
    call writefile(g:results, 'out')
endfunction

function! Equal(what, expected, actual)
    if a:expected ==# a:actual
        call Result('pass')
    else
        call Result('FAIL ' . a:what . ': expected ' . string(a:expected) . ' but got ' . string(a:actual))
    endif
endfunction

" Checks that the buffer has a hex dump that starts with some bytes.
function! IsHex(what, ...)
    call Equal(a:what, 'hex ' . (a:0 ? a:1 : '8950 4e47'), (getline(1) =~# '^0\+: ' ? 'hex ' : 'text ')
        \ . getline(1)[match(getline(1), ': ') + 2 :][: a:0 ? strlen(a:1) - 1 : 8])
    call Equal(a:what . ' b:editHex', 1, get(b:, 'editHex'))
    call Equal(a:what . ' filetype', 'xxd', &filetype)
endfunction

function! IsText(what, first)
    call Equal(a:what, a:first, getline(1))
    call Equal(a:what . ' b:editHex', 0, get(b:, 'editHex'))
endfunction

" Returns the bytes in a file as hex digits.
function! Bytes(file)
    return substitute(system('xxd -p ' . shellescape(a:file)), '\n', '', 'g')
endfunction

" Changes the first bytes in the hex dump.
function! Change(from, to)
    call setline(1, substitute(getline(1), ': ' . a:from, ': ' . a:to, ''))
endfunction

" Returns the output from a command that has an error, or an empty string.
function! Error(command)
    let v:errmsg = ''
    let exception = ''
    redir => output
    try
        execute a:command
    catch
        let exception = v:exception
    finally
        redir END
    endtry
    return exception . v:errmsg ==# '' ? '' : exception . v:errmsg . output
endfunction

" Starts a new undo step, like after typing a command.
function! Step()
    let &l:undolevels = &l:undolevels
endfunction

" Shows that Vim ended normally.
autocmd VimLeavePre * call Result('end')
