"============================================================================
"File:        hexmode.vim
"Description: vim plugin for on hex editing
"Origin:      http://vim.wikia.com/wiki/Improved_hex_editing
"
"============================================================================

if exists("g:loaded_hexmode_plugin") || v:version < 704 || !has("autocmd")
    finish
endif

let g:loaded_hexmode_plugin = 1

" the line continuations fail with the 'compatible' option
let s:cpo = &cpo
set cpo&vim

" auto hexmode file patterns, default none
let g:hexmode_patterns = get(g:, 'hexmode_patterns', '')

" auto hexmode xxd options, default none
let g:hexmode_xxd_options = get(g:, 'hexmode_xxd_options', '')

" highlight the same byte in the other column, default on
let g:hexmode_highlight = get(g:, 'hexmode_highlight', 1)
highlight default link HexmodeByte MatchParen

" ex command for toggling hex mode - define mapping if desired
command -bar -bang Hexmode call s:Toggle(0, {}, <bang>0)

" Each converted buffer has a `b:hexmode` dictionary.
"
"   states:  Undo sequence number -> the state that began with that change.
"            Undo can cross a conversion, so this is how the plugin knows if
"            the buffer currently has a hex dump or the real content.
"   base:    The state before all of the changes in `states`.
"   current: The state that the buffer's options were last set for.
"   writing: Only exists while the hex dump is replaced by the real content in
"            order to write the file.
"   locked:  Only exists for a hex dump that can't be saved. Has the options to
"            restore.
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
    call s:Toggle(0, {}, 0)
endfunction

" Toggle hex mode. `fresh` is 1 when the file was just read. `opts` are the
" options to restore when leaving hex mode, or empty to use the current ones.
" `force` is 1 to leave hex mode when the hex dump has mistakes.
function! s:Toggle(fresh, opts, force)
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
            call s:LeaveHex(a:force)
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
        call s:Lock()
        call s:UpdateDiff()
        call s:Highlight()
    endtry
endfunction

" Before Vim 8.1.0360, this doesn't happen when all lines are replaced.
function! s:UpdateDiff()
    if &l:diff && !has('nvim') && !has('patch-8.1.0360')
        diffupdate
    endif
endfunction

" Other plugins write buffers such as zipfile:a.zip::b or scp://host/file. They
" would write the hex dump, so those buffers can only be viewed as hex.
function! s:Lock()
    if !exists('b:hexmode')
        return
    endif
    if exists('b:hexmode.locked')
        if !b:editHex
            let l:locked = remove(b:hexmode, 'locked')
            let &l:buftype = l:locked.buftype
            let &l:modifiable = l:locked.modifiable
        endif
    elseif b:editHex && s:IsForeign()
        let b:hexmode.locked = {'buftype': &l:buftype, 'modifiable': &l:modifiable}
        setlocal buftype=nowrite nomodifiable
    endif
endfunction

function! s:IsForeign()
    return &l:buftype ==# 'acwrite'
        \ || (bufname('%') =~# '^\a\a\+:' && !filereadable(bufname('%')))
endfunction

function! s:Message(exception)
    return a:exception =~# '^hexmode: ' ? a:exception : 'hexmode: ' . a:exception
endfunction

function! s:EnterHex(fresh, opts)
    if &l:modified && s:IsForeign()
        throw 'hexmode: save the changes first. This buffer can only be viewed as hex.'
    endif
    call s:ClearExample()
    let l:opts = s:GetOptions()
    let l:state = {
        \ 'hex': 1,
        \ 'opts': empty(a:opts) ? l:opts : a:opts,
        \ 'xxd': g:hexmode_xxd_options
        \ }
    let l:raw = tempname()
    let l:dump = tempname()
    try
        call s:WriteTemp(l:raw)
        if !&l:bin && s:IsConverted(l:raw)
            call delete(l:raw)
            call writefile(readfile(expand('%:p'), 'b'), l:raw, 'b')
        endif
        call s:Xxd(l:state.xxd, l:raw, l:dump)
        " Some options, such as -e or -l, can't be reversed.
        let l:state.reversible = s:IsReversible(l:state.xxd, l:raw, l:dump)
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
        call s:MoveToEnd()
    finally
        call delete(l:raw)
        call delete(l:dump)
    endtry
endfunction

" Returns 1 if Vim lost some bytes when it read the file, for example because of
" 'fileencodings' or 'fileformats'. Hex mode must show the real bytes.
function! s:IsConverted(raw)
    let l:file = expand('%:p')
    if &l:modified || !filereadable(l:file) || s:IsCompressed(l:file) || s:IsSame(a:raw, l:file)
        return 0
    endif
    " Don't replace text that is different for another reason. For example, a
    " plugin that decrypts files.
    let l:lines = getline(1, '$')
    call s:LoadText(l:file, s:GetOptions(), '')
    if getline(1, '$') ==# l:lines
        return 1
    endif
    silent keepjumps %delete _
    call setline(1, l:lines)
    return 0
endfunction

function! s:LoadText(file, opts, extra)
    call s:Load(a:file, '++enc=' . (empty(a:opts.fenc) ? &encoding : a:opts.fenc)
        \ . ' ++ff=' . a:opts.ff . a:extra)
    " A byte order mark is an option and not a part of the text.
    if a:opts.bomb && getline(1) =~# "^\uFEFF"
        call setline(1, substitute(getline(1), "^\uFEFF", '', ''))
    endif
endfunction

function! s:LeaveHex(force)
    let l:opts = copy(b:hexmode.current.opts)
    let l:raw = tempname()
    let l:check = tempname()
    try
        call s:Reverse(l:raw, a:force, ':Hexmode!')
        let l:eol = s:HasFinalNewline(l:raw)
        if !l:opts.eof
            let l:opts.eol = l:eol
        endif
        call s:SetOptions(l:opts)
        if l:opts.bin
            call s:Load(l:raw, '++bin')
        else
            call s:LoadText(l:raw, l:opts, ' ++bad=keep')
            " The edited bytes might not be possible with these options.
            let l:same = 0
            try
                call s:WriteTemp(l:check)
                let l:same = s:IsSame(l:raw, l:check)
            catch /^Vim/
            endtry
            if !l:same
                call extend(l:opts, {'bin': 1, 'fenc': '', 'ff': 'unix', 'bomb': 0, 'eol': l:eol, 'eof': 0})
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

" Convert the hex dump in the buffer to a file with the real content. xxd skips
" what it doesn't understand and fills gaps with zeros. Unless `force` is 1, only
" accept a hex dump if the result has the same hex digits. `command` is what the
" user can do to force it.
function! s:Reverse(file, force, command)
    let l:state = b:hexmode.current
    if !l:state.reversible
        throw 'hexmode: xxd can not reverse a hex dump made with "' . l:state.xxd
            \ . '". Change g:hexmode_xxd_options and use :edit! to reload the file.'
    endif
    let l:dump = tempname()
    let l:check = tempname()
    try
        " Another plugin might have changed the options, such as EditorConfig.
        call s:SetOptions({'ft': &l:ft, 'bin': 1, 'fenc': '', 'ff': 'unix', 'bomb': 0, 'eol': 1})
        call s:WriteTemp(l:dump)
        call s:Xxd('-r ' . l:state.xxd, l:dump, a:file)
        if !a:force
            let l:lines = readfile(l:dump)
            " A wrong position can make a huge file. Without lines that were
            " skipped (-a), the hex dump is always larger than the content.
            let l:limit = index(l:lines, '*') < 0 ? ' -l ' . (getfsize(l:dump) + 1) : ''
            call s:Xxd(l:state.xxd . l:limit, a:file, l:check)
            let l:line = s:FindMistake(l:lines, readfile(l:check))
            if l:line
                throw 'hexmode: wrong hex digits or position in line ' . l:line
                    \ . '. Fix it or use ' . a:command
            endif
        endif
    finally
        call delete(l:dump)
        call delete(l:check)
    endtry
endfunction

" Returns the number of the first line with different bytes, or 0.
function! s:FindMistake(dump, check)
    if a:dump ==# a:check
        return 0
    endif
    " Plain hex dumps (-p) have no positions, so lines can have any length.
    if get(a:check, 0, '') !~# '^\x\+:'
        return substitute(join(a:dump, ''), '\s', '', 'g') !=? join(a:check, '')
    endif
    let l:index = 0
    let l:number = 0
    for l:start in range(0, len(a:dump) - 1, 1000)
        " Comparing many lines at once is a lot faster.
        let l:part = a:dump[l:start : l:start + 999]
        if l:part ==# a:check[l:index : l:index + 999]
            let l:index += len(l:part)
            let l:number += len(l:part)
            continue
        endif
        for l:line in l:part
            let l:number += 1
            if l:line =~# '^\s*$'
                continue
            endif
            let l:other = get(a:check, l:index, '')
            if l:line !=# l:other && s:Digits(l:line) !=? s:Digits(l:other)
                " Old versions of xxd write to the wrong place after a mistake.
                let l:wrong = match(map(copy(a:dump), 's:Digits(v:val)'), '[^:[:xdigit:]]') + 1
                return l:wrong ? l:wrong : l:number
            endif
            let l:index += 1
        endfor
    endfor
    return l:index < len(a:check) ? l:number : 0
endfunction

" Returns the position and the hex digits from a line, without the text column.
function! s:Digits(line)
    let l:match = matchlist(a:line, '^0*\(\x\+:\) \(.\{-}\)\%(  .*\)\=$')
    return empty(l:match) ? a:line : l:match[1] . substitute(l:match[2], ' ', '', 'g')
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
    if exists('&key') && !empty(&key)
        throw 'hexmode: encrypted files are not supported'
    endif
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
        if !exists('+fixendofline') && !&l:bin && !&l:eol && &l:fenc !~# '^u\(cs\|tf-\(16\|32\)\)'
            " Before Vim 7.4.785, only 'binary' leaves out the final newline.
            let l:lines = readfile(a:file, 'b')[:-2]
            if &l:ff ==# 'dos' && !empty(l:lines)
                let l:lines[-1] = substitute(l:lines[-1], '\r$', '', '')
            endif
            call writefile(l:lines, a:file, 'b')
        endif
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
    let l:fen = &l:fen
    set cpo-=a
    " :delete would also remove the rest of a closed fold.
    setlocal nofoldenable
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
        let &l:fen = l:fen
        let &cpo = l:cpo
    endtry
endfunction

function! s:GetOptions()
    return {
        \ 'ft': &l:ft,
        \ 'syn': &l:syn,
        \ 'bin': &l:bin,
        \ 'fenc': &l:fenc,
        \ 'ff': &l:ff,
        \ 'bomb': &l:bomb,
        \ 'eol': &l:eol,
        \ 'eof': exists('+endoffile') && &l:endoffile
        \ }
endfunction

function! s:SetOptions(opts)
    " 'binary' must be first. It changes other options.
    let &l:bin = a:opts.bin
    let &l:fenc = a:opts.fenc
    let &l:ff = a:opts.ff
    let &l:bomb = a:opts.bomb
    let &l:eol = a:opts.eol
    if exists('+endoffile')
        " This adds a CTRL-Z when writing.
        let &l:endoffile = get(a:opts, 'eof')
    endif
    " An undo file could bring back a hex dump after the file is opened again.
    setlocal noundofile
    if &l:ft !=# a:opts.ft
        let &l:ft = a:opts.ft
    endif
    if has_key(a:opts, 'syn') && &l:syn !=# a:opts.syn
        let &l:syn = a:opts.syn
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
    for l:name in split('abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ<>', '\zs')
        let l:pos = getpos("'" . l:name)
        if l:pos[1] > 0 && (l:name !~# '\u' || l:pos[0] == bufnr('%'))
            call add(l:marks, ["'" . l:name, l:pos])
        endif
    endfor
    return l:marks
endfunction

" The other windows with this buffer also lose their position.
function! s:GetViews()
    let l:views = []
    if exists('*win_execute')
        for l:id in win_findbuf(bufnr('%'))
            if l:id != win_getid()
                call win_execute(l:id, 'let w:hexmode_view = winsaveview()')
                call add(l:views, l:id)
            endif
        endfor
    endif
    return l:views
endfunction

" The example in Vim's :help hex-editing uses a group called Binary. It would
" convert the file a second time.
function! s:ClearExample()
    if exists('#Binary#BufWritePre')
        autocmd! Binary
    endif
endfunction

" Stop Vim from writing the file.
function! s:Refuse(message)
    let l:message = s:Message(a:message) . ' (file not written)'
    " With `:silent!`, Vim ignores exceptions and would write the hex dump.
    let l:interrupt = exists('*interrupt')
    if l:interrupt || (has('unix') && !has('nvim'))
        echohl ErrorMsg
        echomsg l:message
        echohl None
        if l:interrupt
            call interrupt()
        else
            call system('kill -INT ' . getpid())
        endif
    endif
    throw l:message
endfunction

" Before writing a part of the buffer, or adding to a file.
function! s:StartPart(append)
    if !exists('b:hexmode')
        return
    endif
    if a:append && line("'[") <= 1 && line("']") == line('$')
        call s:StartWrite()
        return
    endif
    " This writes the selected lines as text. That's fine for other files.
    if b:editHex && resolve(expand('<afile>:p')) ==# resolve(expand('%:p'))
        call s:Refuse('hexmode: use :write without a range')
    endif
endfunction

" After a crash, `vim -r` without -b restores a hex dump that this plugin doesn't
" know about.
function! s:CheckRecovered()
    let l:dump = '^0\{7,}: \x\x'
    let l:file = expand('<afile>:p')
    if !v:cmdbang && getline(1) =~# l:dump && getfsize(l:file) > 0
        \ && get(readfile(l:file, '', 1), 0, '') !~# l:dump
        call s:Refuse('hexmode: this would replace the file with a hex dump. To recover a file, use'
            \ . ' "vim -b -r file". Use :w! to write it anyway')
    endif
endfunction

" Before writing, replace the hex dump with the real content.
function! s:StartWrite()
    if !exists('b:hexmode')
        call s:CheckRecovered()
        return
    endif
    let l:error = ''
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
        call s:Reverse(l:raw, v:cmdbang, ':w! to write it anyway')
        call s:ClearExample()
        let l:writing = {'state': l:state, 'view': winsaveview(), 'views': s:GetViews(),
            \ 'marks': s:GetMarks(), 'ma': l:oldma}
        let l:opts = {'ft': &l:ft, 'bin': 1, 'fenc': '', 'ff': 'unix', 'bomb': 0,
            \ 'eol': s:HasFinalNewline(l:raw)}
        call s:SetOptions(l:opts)
        call s:UndoJoin()
        call s:Load(l:raw, '++bin')
        let b:hexmode.states[undotree().seq_cur] = {'hex': 0, 'opts': l:opts, 'writing': 1}
        let b:hexmode.writing = l:writing
        " Another autocommand could change the real content, such as removing
        " whitespace at the end of lines.
        let l:oldma = 0
    catch
        let l:error = v:exception
    finally
        call delete(l:raw)
        let &l:mod = l:mod
        let &l:ma = l:oldma
        let &l:ro = l:oldro
    endtry
    if !empty(l:error)
        call s:Refuse(l:error)
    endif
endfunction

" After writing, show the hex dump again. This is also used when writing failed,
" because then there is no BufWritePost event.
function! s:FinishWrite()
    if !exists('b:hexmode.writing')
        return
    endif
    let l:writing = remove(b:hexmode, 'writing')
    let &l:ma = l:writing.ma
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
        for l:id in l:writing.views
            call win_execute(l:id, 'call winrestview(w:hexmode_view) | unlet w:hexmode_view')
        endfor
        call s:UpdateDiff()
    catch
        " The real content is still in the buffer.
        let &l:ft = l:writing.state.opts.ft
        call s:Record({'hex': 0, 'opts': s:GetOptions()})
        echohl ErrorMsg
        echomsg s:Message(v:exception)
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
            let &l:ma = remove(b:hexmode, 'writing').ma
        endif
        call s:Record({'hex': 0, 'opts': s:GetOptions()})
    endif
    if s:IsHexmodeEditable()
        unlet! b:hexmode
        let b:editHex = 0
        call s:Toggle(1, l:opts, 0)
    endif
endfunction

" Returns 1 if the gzip plugin handles this file type.
function! s:IsCompressed(file)
    let l:extension = matchstr(a:file, '\.\zs\w\+$')
    return !empty(l:extension) && exists('#gzip#BufReadPost#*.' . l:extension)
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
    " Not for help and other special buffers. They might copy 'binary'.
    if !empty(&l:buftype)
        return 0
    endif

    " The gzip plugin reads and writes with 'binary', which is not a reason to
    " use hex mode. See https://github.com/fidian/hexmode/issues/27 and 38.
    if s:IsCompressed(expand('<afile>'))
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

" Highlight the text for the selected hex digits, or the hex digits for the
" selected text.
function! s:Highlight()
    if exists('w:hexmode_match')
        silent! call matchdelete(w:hexmode_match)
        unlet w:hexmode_match
    endif
    if !g:hexmode_highlight || !exists('b:hexmode') || !b:editHex
        \ || !get(b:hexmode.current, 'reversible')
        return
    endif
    let l:mode = mode()
    let l:to = [line('.'), col('.')]
    let l:from = l:mode =~# "^[vV\<C-V>]" ? getpos('v')[1:2] : l:to
    if l:from[0] > l:to[0] || (l:from[0] == l:to[0] && l:from[1] > l:to[1])
        let [l:from, l:to] = [l:to, l:from]
    endif
    let l:patterns = []
    " Only the visible lines, because a selection can be large.
    let l:start = max([l:from[0], min([line('w0'), line('.')])])
    let l:end = min([l:to[0], max([line('w$'), line('.')])])
    for l:line in range(l:start, l:end)
        let l:first = l:line == l:from[0] ? l:from[1] : 1
        let l:last = l:line == l:to[0] ? l:to[1] : 9999
        if l:mode ==# "\<C-V>"
            let l:first = min([l:from[1], l:to[1]])
            let l:last = max([l:from[1], l:to[1]])
        endif
        let [l:first, l:last] = s:OtherColumn(getline(l:line), l:first, l:last)
        if l:first <= l:last
            call add(l:patterns, printf('\%%%dl\%%>%dc\%%<%dc.', l:line, l:first - 1, l:last + 1))
        endif
    endfor
    if !empty(l:patterns)
        let w:hexmode_match = matchadd('HexmodeByte', join(l:patterns, '\|'))
    endif
endfunction

" Find the first and last column in the hex digits for columns in the text, or
" the other way around. The first is after the last if there are none.
function! s:OtherColumn(line, first, last)
    let l:hex = matchend(a:line, '^\x\+: ')
    let l:end = match(a:line, '  ', l:hex)
    let l:bytes = s:CountDigits(a:line, l:hex, l:end) / 2
    " The text is always at the end of the line and has one column for each byte.
    let l:text = strlen(a:line) - l:bytes
    if l:hex < 0 || l:end < 0 || a:line[l:text - 2 : l:text - 1] !=# '  '
        return [1, 0]
    endif
    if a:first <= l:end
        return [l:text + s:CountDigits(a:line, l:hex, a:first - 1) / 2 + 1,
            \ l:text + (s:CountDigits(a:line, l:hex, min([a:last, l:end])) + 1) / 2]
    endif
    let l:first = max([a:first - l:text, 1])
    let l:last = min([a:last - l:text, l:bytes])
    if l:first > l:last
        return [1, 0]
    endif
    return [matchend(a:line, '^\x\+: \%( *\x\)\{' . (l:first * 2 - 1) . '}'),
        \ matchend(a:line, '^\x\+: \%( *\x\)\{' . (l:last * 2) . '}')]
endfunction

function! s:CountDigits(line, start, end)
    return strlen(substitute(strpart(a:line, a:start, max([a:end - a:start, 0])), ' ', '', 'g'))
endfunction

" Convert after the autocommands of other plugins, so they don't change the real
" content. This moves the autocommand to the end of the list.
function! s:MoveToEnd()
    autocmd! hexmode BufWritePre
    autocmd hexmode BufWritePre * call s:StartWrite()
endfunction

" Remove the autocommands from the example in Vim's :help hex-editing.
augroup Binary
    au!
augroup END

" autocmds to automatically enter hex mode and handle file writes properly
augroup hexmode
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
    au FileAppendPre * call s:StartPart(1)
    au FileWritePre * call s:StartPart(0)

    " after writing a binary file, if we're in hex mode, restore hex mode
    au BufWritePost,FileAppendPost * call s:FinishWrite()

    " When writing fails there is no BufWritePost. These events only happen
    " when Vim waits for the next command, so never while writing.
    au BufEnter,CursorHold * call s:FinishWrite()
    if exists('##TextChanged')
        au TextChanged,TextChangedI * call s:FinishWrite()
    endif

    au BufEnter * call s:MoveToEnd()

    au BufEnter,WinEnter,CursorMoved,CursorMovedI * call s:Highlight()
    if exists('##ModeChanged')
        au ModeChanged * call s:Highlight()
    endif
augroup END

let &cpo = s:cpo
unlet s:cpo

" vim: set et sts=4 sw=4:
