"============================================================================
"File:        hexmode.vim
"Description: vim plugin for on hex editing
"Origin:      http://vim.wikia.com/wiki/Improved_hex_editing
"
"============================================================================

if exists("g:loaded_hexmode_plugin")
    finish
endif

let g:loaded_hexmode_plugin = 1

" auto hexmode file patterns, default none
let g:hexmode_patterns = get(g:, 'hexmode_patterns', '')

" auto hexmode xxd options, default none
let g:hexmode_xxd_options = get(g:, 'hexmode_xxd_options', '')

" ex command for toggling hex mode - define mapping if desired
command -bar Hexmode call ToggleHex()

" Each converted buffer has a `b:hexmode` dictionary.
"
"   states:  Undo sequence number -> the state that began with that change.
"            Undo can cross a conversion, so this is how the plugin knows if
"            the buffer currently has a hex dump or the real content.
"   base:    The state before all of the changes in `states`.
"   current: The state that the buffer's options were last set for.
"   writing: Only exists while the hex dump is replaced by the real content in
"            order to write the file.
"
" A state has these properties.
"
"   hex:        1 if the buffer has a hex dump, 0 for the real content.
"   opts:       The options to use for the real content.
"   xxd:        The xxd options that were used to make the hex dump.
"   reversible: 0 if xxd can't turn the hex dump back into the same bytes.
"
" `b:editHex` is 1 when in hex mode. Other scripts may read it.

" helper function to toggle hex mode
function ToggleHex()
    call s:Toggle(0, {})
endfunction

" Toggle hex mode. `fresh` is 1 when the file was just read. `opts` are the
" options to restore when leaving hex mode, or empty to use the current ones.
function! s:Toggle(fresh, opts)
    " hex mode should be considered a read-only operation
    " save values for modified and read-only for restoration later,
    " and clear the read-only flag for now
    let l:modified = &l:modified
    let l:oldreadonly = &l:readonly
    let l:oldmodifiable = &l:modifiable
    setlocal noreadonly
    setlocal modifiable
    try
        call s:Sync()
        if exists('b:editHex') && b:editHex
            call s:LeaveHex()
        else
            call s:EnterHex(a:fresh, a:opts)
        endif
    catch
        echohl ErrorMsg
        echomsg s:Message(v:exception)
        echohl None
    finally
        " restore values for modified and read only state
        let &l:modified = l:modified
        let &l:readonly = l:oldreadonly
        let &l:modifiable = l:oldmodifiable
    endtry
endfunction

function! s:Message(exception)
    return a:exception =~# '^hexmode: ' ? a:exception : 'hexmode: ' . a:exception
endfunction

function! s:EnterHex(fresh, opts)
    let l:opts = s:GetOptions()
    let l:state = {
        \ 'hex': 1,
        \ 'opts': empty(a:opts) ? l:opts : a:opts,
        \ 'xxd': g:hexmode_xxd_options,
        \ 'reversible': 1
        \ }
    let l:raw = tempname()
    let l:dump = tempname()
    try
        call s:WriteTemp(l:raw)
        call s:Xxd(l:state.xxd, l:raw, l:dump)
        " Some options, such as -e or -l, can't be reversed.
        if !empty(l:state.xxd)
            let l:state.reversible = s:IsReversible(l:state.xxd, l:raw, l:dump)
        endif
        if !exists('b:hexmode')
            let b:hexmode = {'states': {}, 'base': {'hex': 0, 'opts': l:opts}}
        endif
        call s:SetHexOptions()
        if a:fresh
            " Undo must not go back to before the file was converted.
            let l:ul = &l:ul
            setlocal ul=-1
            call s:Load(l:dump, '++bin')
            let &l:ul = l:ul
        else
            call s:Load(l:dump, '++bin')
        endif
        call s:Record(l:state)
    finally
        call delete(l:raw)
        call delete(l:dump)
    endtry
endfunction

function! s:LeaveHex()
    let l:opts = copy(b:hexmode.current.opts)
    let l:raw = tempname()
    let l:check = tempname()
    try
        call s:Reverse(l:raw)
        let l:opts.eol = s:HasFinalNewline(l:raw)
        call s:SetOptions(l:opts)
        if l:opts.bin
            call s:Load(l:raw, '++bin')
        else
            call s:Load(l:raw, '++enc=' . (empty(l:opts.fenc) ? &encoding : l:opts.fenc)
                \ . ' ++ff=' . l:opts.ff . ' ++bad=keep')
            " A byte order mark is an option and not a part of the text.
            if l:opts.bomb && getline(1) =~# "^\uFEFF"
                call setline(1, substitute(getline(1), "^\uFEFF", '', ''))
            endif
            " The edited bytes might not be possible with these options.
            let l:same = 0
            try
                call s:WriteTemp(l:check)
                let l:same = s:IsSame(l:raw, l:check)
            catch /^Vim/
            endtry
            if !l:same
                call extend(l:opts, {'bin': 1, 'fenc': '', 'ff': 'unix', 'bomb': 0})
                call s:SetOptions(l:opts)
                call s:Load(l:raw, '++bin')
            endif
        endif
        call s:Record({'hex': 0, 'opts': l:opts})
    finally
        call delete(l:raw)
        call delete(l:check)
    endtry
endfunction

" Convert the hex dump in the buffer to a file with the real content.
function! s:Reverse(file)
    let l:state = b:hexmode.current
    if !l:state.reversible
        throw 'hexmode: xxd can not reverse a hex dump made with "' . l:state.xxd
            \ . '". Change g:hexmode_xxd_options and use :edit! to reload the file.'
    endif
    let l:dump = tempname()
    try
        call s:WriteTemp(l:dump)
        call s:Xxd('-r ' . l:state.xxd, l:dump, a:file)
    finally
        call delete(l:dump)
    endtry
endfunction

" Run xxd on files. This avoids Vim's filter commands because those change the
" bytes, depending on 'binary', 'fileencoding', 'fileformat' and 'fixeol', and
" they replace the buffer with the error message when xxd fails.
function! s:Xxd(options, from, to)
    let l:output = system('xxd ' . a:options . ' ' . shellescape(a:from) . ' ' . shellescape(a:to))
    if v:shell_error || !filereadable(a:to)
        throw 'hexmode: xxd failed: ' . substitute(l:output, '\_s\+', ' ', 'g')
    endif
endfunction

function! s:IsReversible(options, raw, dump)
    let l:check = tempname()
    try
        call s:Xxd('-r ' . a:options, a:dump, l:check)
        return s:IsSame(a:raw, l:check)
    catch /^hexmode: /
        return 0
    finally
        call delete(l:check)
    endtry
endfunction

function! s:IsSame(file1, file2)
    return getfsize(a:file1) == getfsize(a:file2)
        \ && readfile(a:file1, 'b') ==# readfile(a:file2, 'b')
endfunction

function! s:HasFinalNewline(file)
    return getfsize(a:file) != 0 && readfile(a:file, 'b', -1) ==# ['']
endfunction

" Write exactly what is in the buffer to a temporary file, without side effects
" for the buffer.
function! s:WriteTemp(file)
    let l:cpo = &cpo
    let l:write = &write
    let l:udf = &l:udf
    set cpo-=A cpo-=F cpo-=+ write
    setlocal noundofile
    if exists('+fixendofline')
        let l:fixeol = &l:fixendofline
        setlocal nofixendofline
    endif
    try
        silent execute 'noautocmd keepalt write! ' . fnameescape(a:file)
    finally
        let &cpo = l:cpo
        let &write = l:write
        let &l:udf = l:udf
        if exists('l:fixeol')
            let &l:fixendofline = l:fixeol
        endif
    endtry
endfunction

" Replace the buffer with a file.
function! s:Load(file, options)
    let l:cpo = &cpo
    set cpo-=a
    try
        silent keepjumps %delete _
        if getfsize(a:file) != 0
            " In Ex mode, :read removes an empty line but keeps this one.
            call setline(1, 'x')
            silent execute 'noautocmd keepalt keepjumps 0read ' . a:options . ' ' . fnameescape(a:file)
            silent keepjumps $delete _
        endif
        keepjumps call cursor(1, 1)
    finally
        let &cpo = l:cpo
    endtry
endfunction

function! s:GetOptions()
    return {
        \ 'ft': &l:ft,
        \ 'bin': &l:bin,
        \ 'fenc': &l:fenc,
        \ 'ff': &l:ff,
        \ 'bomb': &l:bomb,
        \ 'eol': &l:eol
        \ }
endfunction

function! s:SetOptions(opts)
    " 'binary' must be first. It changes other options.
    let &l:bin = a:opts.bin
    let &l:fenc = a:opts.fenc
    let &l:ff = a:opts.ff
    let &l:bomb = a:opts.bomb
    let &l:eol = a:opts.eol
    " An undo file could bring back a hex dump after the file is opened again.
    setlocal noundofile
    if &l:ft !=# a:opts.ft
        let &l:ft = a:opts.ft
    endif
endfunction

function! s:SetHexOptions()
    call s:SetOptions({'ft': 'xxd', 'bin': 1, 'fenc': '', 'ff': 'unix', 'bomb': 0, 'eol': 1})
endfunction

" Remember the state that starts with the most recent change.
function! s:Record(state)
    let b:hexmode.states[undotree().seq_cur] = a:state
    let b:hexmode.current = a:state
    let b:editHex = a:state.hex
endfunction

" Find the state for the current position in the undo tree.
function! s:FindState()
    let l:tree = undotree()
    let l:states = b:hexmode.states
    if has_key(l:states, l:tree.seq_cur)
        return l:states[l:tree.seq_cur]
    endif
    let l:all = {}
    let l:path = s:UndoPath(l:tree.entries, l:tree.seq_cur, [], l:all)
    for l:seq in reverse(l:path)
        if has_key(l:states, l:seq)
            return l:states[l:seq]
        endif
    endfor
    " Vim forgets old changes. They are before everything that's in the tree.
    let l:newest = -1
    for l:seq in keys(l:states)
        if !has_key(l:all, l:seq) && str2nr(l:seq) > l:newest
            let l:newest = str2nr(l:seq)
        endif
    endfor
    return l:newest < 0 ? b:hexmode.base : l:states[l:newest]
endfunction

" List the changes that lead to change number `seq`. Adds every change in the
" tree to `all`.
function! s:UndoPath(entries, seq, path, all)
    let l:path = copy(a:path)
    let l:found = []
    for l:entry in a:entries
        if has_key(l:entry, 'alt')
            let l:result = s:UndoPath(l:entry.alt, a:seq, l:path, a:all)
            if !empty(l:result)
                let l:found = l:result
            endif
        endif
        let a:all[l:entry.seq] = 1
        call add(l:path, l:entry.seq)
        if l:entry.seq == a:seq
            let l:found = copy(l:path)
        endif
    endfor
    return l:found
endfunction

" Correct the mode when undo or redo crossed a conversion.
function! s:Sync()
    if !exists('b:hexmode')
        return
    endif
    call s:FinishWrite()
    let l:state = s:FindState()
    if l:state.hex != b:editHex
        if l:state.hex
            call s:SetHexOptions()
        else
            call s:SetOptions(l:state.opts)
        endif
    endif
    let b:hexmode.current = l:state
    let b:editHex = l:state.hex
endfunction

function! s:UndoJoin()
    try
        undojoin
    catch /^Vim\%((\a\+)\)\=:E790/
    endtry
endfunction

" Replacing all lines removes the marks.
function! s:GetMarks()
    let l:marks = []
    for l:name in split('abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ', '\zs')
        let l:pos = getpos("'" . l:name)
        if l:pos[1] > 0 && (l:name =~# '\l' || l:pos[0] == bufnr('%'))
            call add(l:marks, ["'" . l:name, l:pos])
        endif
    endfor
    return l:marks
endfunction

" Before writing, replace the hex dump with the real content. An exception
" stops Vim from writing the file.
function! s:StartWrite()
    if !exists('b:hexmode')
        return
    endif
    let l:oldro = &l:ro
    let l:oldma = &l:ma
    let l:mod = &l:mod
    setlocal noro ma
    let l:raw = tempname()
    try
        call s:Sync()
        if !b:editHex
            return
        endif
        let l:state = b:hexmode.current
        let l:writing = {'state': l:state, 'view': winsaveview(), 'marks': s:GetMarks()}
        call s:Reverse(l:raw)
        let l:opts = {'ft': &l:ft, 'bin': 1, 'fenc': '', 'ff': 'unix', 'bomb': 0,
            \ 'eol': s:HasFinalNewline(l:raw)}
        call s:SetOptions(l:opts)
        call s:UndoJoin()
        call s:Load(l:raw, '++bin')
        let b:hexmode.states[undotree().seq_cur] = {'hex': 0, 'opts': l:opts, 'writing': 1}
        let b:hexmode.writing = l:writing
    catch
        " With `:silent!`, Vim ignores exceptions and would write the hex dump.
        if exists('*interrupt')
            echohl ErrorMsg
            echomsg s:Message(v:exception) . ' (file not written)'
            echohl None
            call interrupt()
        endif
        throw s:Message(v:exception) . ' (file not written)'
    finally
        call delete(l:raw)
        let &l:mod = l:mod
        let &l:ma = l:oldma
        let &l:ro = l:oldro
    endtry
endfunction

" After writing, show the hex dump again. This is also used when writing failed,
" because then there is no BufWritePost event.
function! s:FinishWrite()
    if !exists('b:hexmode.writing')
        return
    endif
    let l:writing = remove(b:hexmode, 'writing')
    if !has_key(s:FindState(), 'writing')
        " The hex dump is already back because of undo.
        return
    endif
    let l:oldro = &l:ro
    let l:oldma = &l:ma
    let l:mod = &l:mod
    setlocal noro ma
    let l:raw = tempname()
    let l:dump = tempname()
    try
        call s:WriteTemp(l:raw)
        call s:Xxd(l:writing.state.xxd, l:raw, l:dump)
        call s:UndoJoin()
        call s:SetHexOptions()
        call s:Load(l:dump, '++bin')
        call s:Record(l:writing.state)
        for l:mark in l:writing.marks
            call setpos(l:mark[0], l:mark[1])
        endfor
        call winrestview(l:writing.view)
    catch /^hexmode: /
        " The real content is still in the buffer.
        call s:Record({'hex': 0, 'opts': s:GetOptions()})
        echohl ErrorMsg
        echomsg v:exception
        echohl None
    finally
        call delete(l:raw)
        call delete(l:dump)
        let &l:mod = l:mod
        let &l:ma = l:oldma
        let &l:ro = l:oldro
        " Start a new undo step.
        let &l:ul = &l:ul
    endtry
endfunction

" After reading a file, the buffer has the real content. Convert to hex for
" binary files automatically.
function! s:AfterRead()
    let l:opts = {}
    if exists('b:hexmode')
        if b:hexmode.current.hex && !exists('b:hexmode.reading')
            " Nothing was read. Another script used :doautocmd.
            return
        endif
        unlet! b:hexmode.reading
        if b:hexmode.current.hex
            " This is a reload. Hex mode changed the options.
            let l:opts = b:hexmode.current.opts
        endif
        if exists('b:hexmode.writing')
            unlet b:hexmode.writing
        endif
        call s:Record({'hex': 0, 'opts': s:GetOptions()})
    endif
    if s:IsHexmodeEditable()
        unlet! b:hexmode
        let b:editHex = 0
        call s:Toggle(1, l:opts)
    endif
endfunction

" Detection of a binary buffer is difficult to do right.  This used to call
" `file -ibL` on the file being edited and inspect the results.
" Unfortunately, calling `system()` during BufReadPre and BufReadPost
" passes control to an external program temporarily.  This is bad because the
" terminal was sent codes asking for the current cursor position, among
" other things, and the terminal has a good chance of sending its response
" right when the external program is executing.  Sadly, vim does not get
" these escape sequences.  Want more details?  See fidian/hexmode#17.
function! s:IsHexmodeEditable()
    " Hexmode conflicts with the gzip plugin. Because we can't detect if
    " `vim -b` was used on the command line and because we can't disable
    " gzip, Hexmode must be disabled.
    " See https://github.com/fidian/hexmode/issues/27
    let l:file = expand('<afile>:p')
    if l:file =~ '\.\(bz2\|gz\|lzma\|xz\|Z\)$'
        return 0
    endif

    " Newer versions of the gzip plugin support more file types.
    let l:extension = matchstr(l:file, '\.\zs\w\+$')
    if !empty(l:extension) && exists('#gzip#BufReadPost#*.' . l:extension)
        return 0
    endif

    " Otherwise, vim -b file should always work.
    if &l:binary
        return 1
    endif

    " Probably not a binary file or else we don't want to flip into binary
    " editing mode. See issues #31 and #35.
    return 0
endfunction

" autocmds to automatically enter hex mode and handle file writes properly
if has("autocmd")
    " vim -b : edit binary using xxd-format!
    augroup Binary
        au!

        " Set binary option for all binary files before reading them.
        if !empty(g:hexmode_patterns)
            execute printf('au BufReadPre %s setlocal binary', g:hexmode_patterns)
        endif

        au BufReadPre *
            \ if exists('b:hexmode') |
            \   let b:hexmode.reading = 1 |
            \ endif
        au BufReadPost * call s:AfterRead()

        " When the text is freed, the next time the buffer is made active it
        " will re-read the text and thus not match the correct mode, we will
        " need to convert it again if the buffer is again loaded.
        au BufUnload *
            \ if getbufvar(str2nr(expand('<abuf>')), 'editHex') == 1 |
            \   call setbufvar(str2nr(expand('<abuf>')), 'editHex', 0) |
            \ endif

        " before writing a file when editing in hex mode, convert back to non-hex
        au BufWritePre * call s:StartWrite()

        " after writing a binary file, if we're in hex mode, restore hex mode
        au BufWritePost * call s:FinishWrite()

        " When writing fails there is no BufWritePost. These events only happen
        " when Vim waits for the next command, so never while writing.
        au BufEnter,CursorHold * call s:FinishWrite()
        if exists('##TextChanged')
            au TextChanged,TextChangedI * call s:FinishWrite()
        endif
    augroup END
endif

" vim: set et sts=4 sw=4:
