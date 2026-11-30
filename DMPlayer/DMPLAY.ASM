; DMPLAY.ASM - DMPLAY 1.1, the DOS Movie Player.  One program, two engines, chosen by the type of the movie file:
;
;     DMPLAY [options] [FILE]
;
;   graphics engine : SMV / SMx / SMVC movies  - VGA mode 13h, 1x1 pixel updates, streamed from disk through ring buffers in extended memory   (salute edition player)
;   text engine     : ASCII anime, BAFH / BAFP / N4wH .DAT movies - 80x25 text mode, user-defined glyph fonts, Huffman+LZSS packed (the Bad Apple player of stampress)
;
; The movie is opened, its first bytes decide the engine, and the command line, the help text, the memory policy and the sound track options are shared.
; This file is the single source (nasm -f bin -o DMPLAY.COM DMPLAY.ASM); it is composed from src/shell.asm, src/ascii_engine.asm and src/smv_engine.asm by tools/compose.py.
;
; Memory map of the COM segment: the shell and the text engine come first and stay intact in both modes; the graphics engine follows.  The work memory of the text
; engine (BA_BSS, 47686 bytes) overlays the graphics engine - which is dead once a text-mode movie has been chosen - and is cleared before the text engine starts.
; Salute edition: the stamp  Swan@0x557  is the key of the SMx files (graphics) and of the signed N4wH files (text); on the loading screens it is written black on black
; in the last text row (SPACE = gray background shows it); -q selects the other loading blessing.

bits 16
cpu 386
org 100h

BA_BSS          equ 3000h               ; start of the text engine's work memory (>= the end of the text engine; checked by tests/test_layout.py)
FE_COMLIMIT     equ 0FC00h              ; BA_BSS + BA_BSS_SIZE must stay below this (the stack lives at the top of the segment)
; the text engine's work memory: offsets from BA_BSS (generated from the .bss section of the original player)
BA_BSS_SIZE equ 47686
ba_hdr equ BA_BSS+0          ; 16 bytes
ba_fontbuf equ BA_BSS+16          ; 4096 bytes
ba_beepbuf equ BA_BSS+4112          ; 15120 bytes
ba_shadowbuf equ BA_BSS+19232          ; 4000 bytes
ba_iobuf equ BA_BSS+23232          ; 2048 bytes
ba_hsymtbl equ BA_BSS+25280          ; 98 bytes
ba_hofftbl equ BA_BSS+25378          ; 98 bytes
ba_hsymarr equ BA_BSS+25476          ; 1038 bytes
ba_hoffarr equ BA_BSS+26514          ; 52 bytes
ba_xlattab equ BA_BSS+26566          ; 256 bytes
ba_window equ BA_BSS+26822          ; 20864 bytes

start:
        jmp     smv_start               ; the graphics engine's entry parses the command line, then calls detect_type (below) which may hand over to the text engine

; ============================================================================ shell: which engine?
; Called by the graphics engine's start-up after the command line is parsed (and the first *.SMV of the folder has been picked when no file was named).
; Returns for a graphics movie (or anything it does not know: the graphics engine reports that); never returns for a text-mode movie.
detect_type:
        mov     dx, moviename
        call    fe_probe
        test    al, al
        jnz     .known
        cmp     byte [moviegiven], 0            ; no file named, no MOVIE.SMV, no *.SMV: try BADAPPLE.DAT
        jne     .ret
        mov     si, fe_defdat
        mov     di, moviename
        call    fe_copy
        mov     dx, moviename
        call    fe_probe
        test    al, al
        jnz     .known
        mov     si, fe_defsmv                   ; nothing at all: back to the graphics default name (its error message says what is missing)
        mov     di, moviename
        call    fe_copy
        ret
.known: cmp     al, 2
        je      near ba_launch
.ret:   ret

; DX = ASCIIZ name; AL = 0 unreadable / unknown, 1 graphics (S,M + V/x), 2 text mode (BAF? or N4w?)
fe_probe:
        mov     ax, 3D00h
        int     21h
        jc      .no
        mov     bx, ax
        mov     ah, 3Fh
        mov     cx, 4
        mov     dx, fe_hdr
        int     21h
        mov     cx, ax
        jc      .cl
        cmp     cx, 4
        je      .cl
        xor     cx, cx
.cl:    mov     ah, 3Eh
        int     21h
        cmp     cx, 4
        jne     .no
        cmp     word [fe_hdr], 4D53h            ; 'S','M' (SMV1 SMV2 SMx1 SMx2 SMVC)
        je      .gfx
        cmp     byte [fe_hdr], 'B'
        jne     .n4
        cmp     word [fe_hdr+1], 4641h          ; 'B','A','F'
        jne     .no
        jmp     .txt
.n4:    cmp     byte [fe_hdr], 'N'
        jne     .no
        cmp     word [fe_hdr+1], 7734h          ; 'N','4','w'
        jne     .no
.txt:   mov     al, 2
        ret
.gfx:   mov     al, 1
        ret
.no:    xor     al, al
        ret

fe_copy:                                        ; ASCIIZ string SI -> DI (terminator included)
.c:     lodsb
        stosb
        test    al, al
        jnz     .c
        ret

fe_print_dec:                                   ; EAX unsigned decimal (DOS), keeps all registers
        push    eax
        push    ebx
        push    ecx
        push    edx
        mov     ebx, 10
        xor     cx, cx
.d1:    xor     edx, edx
        div     ebx
        push    dx
        inc     cx
        test    eax, eax
        jnz     .d1
.d2:    pop     dx
        add     dl, '0'
        mov     ah, 2
        int     21h
        loop    .d2
        pop     edx
        pop     ecx
        pop     ebx
        pop     eax
        ret

; ---- the text-mode engine takes over: copy the parsed names and options into its variables, clear its work memory, go
ba_launch:
        call    default_spk                     ; no -a / -n: FILE.SPK next to the movie, when it exists (else the engine's own BADAPPLE.SPK)
        mov     si, moviename
        mov     di, ba_datname
        call    fe_copy
        cmp     byte [spkname], 0
        je      .nospk
        mov     si, spkname
        mov     di, ba_aname
        call    fe_copy
.nospk: mov     al, [qflag]
        mov     [ba_qflag], al
        cmp     byte [noaud], 0
        je      .snd
        mov     byte [ba_aflag], 0              ; -n: the melody inside the movie
.snd:   mov     di, BA_BSS
        mov     cx, BA_BSS_SIZE
        xor     al, al
        cld
        rep stosb                               ; (this clears the graphics engine and its variables: everything needed has been copied)
        jmp     ba_start

; ---- shared messages and the one help text
msg_usage       db 'DMPLAY 1.1 - DOS Movie Player: graphics (SMV) and ASCII-anime (text mode) movies in one program', 13, 10
                db 'usage: DMPLAY [options] [FILE]', 13, 10
                db '  FILE     movie - the type is recognised from the file: SMV / SMx / SMVC = 320x200 graphics, BAFH / BAFP / N4wH (.DAT) = ASCII anime in 80x25 text mode', 13, 10
                db '           (no FILE: the first *.SMV of the folder - a combined movie+sound file plays by itself - else BADAPPLE.DAT)', 13, 10
                db '  -a FILE  PC-speaker PWM audio track, SPKA ADPCM 4/2-bit; overrides the sound inside a combined file', 13, 10
                db '           (default: the sound inside the combined file, else FILE.SPK next to the movie, else BADAPPLE.SPK)', 13, 10
                db '  -n       no audio track (ASCII anime: the melody inside the movie is played)', 13, 10
                db '  -q       alternate loading blessing', 13, 10
                db '  -m KB    extended memory to use (default: all that is free). Text mode: the movie is unpacked into memory when it fits, else the packed file streams from disk', 13, 10
                db '           through a ring of that memory (the sound track is kept in memory)', 13, 10
                db '  graphics only:  -c KB biggest disk read 2..32   -p KB preload before the first frame', 13, 10
                db '                  -k N decode ahead 0..2   -d never drop frames   -v no vsync wait   -l loop   -f free-run: no timing, no sound, prints the decoding speed', 13, 10
                db '  text mode only: -s always stream the packed movie from disk (smallest memory use; chosen automatically when the unpacked movie does not fit)', 13, 10
                db '                  -h / -t audio at 1/2 / 2/3 of the rate (4-bit tracks; less CPU)', 13, 10
                db 'keys:    ESC quit, M mute, SPACE pause (while loading: gray background)', 13, 10
                db 'needs:   386+ and VGA. Graphics: HIMEM.SYS - or nothing, the player then finds the extended memory itself; EMM386 works, slower.', 13, 10
                db '         Text mode: HIMEM.SYS (XMS); EMM386 works.', 13, 10, '$'
msg_movie_bad   db 'the movie is missing or not a valid SMV / BAFH / BAFP / N4wH file', 13, 10, '$'
msg_nomem       db 'not enough conventional memory for the text-mode engine (about 64 KB + 20 KB free behind the program are needed)', 13, 10, '$'
msg_xms_found   db 'XMS found: $'
msg_xms_need    db ' KB, needed: $'
msg_xms_end     db ' KB - nothing was played (a smaller movie, -s, or more free extended memory)', 13, 10, '$'
fe_defdat       db 'BADAPPLE.DAT', 0
fe_defsmv       db 'MOVIE.SMV', 0
fe_hdr          dd 0
ba_amode        db 0                            ; -h / -t are set by the shared command line parser straight into the text engine's variable (the engine uses this copy)


; ============================================================================ text-mode engine (ASCII anime: BAFH / BAFP / N4wH movies)
; Ported from the stampress player BADAPPLE.ASM (BAPERF configuration, byte-identical when assembled alone) by tools/port_badapple.py; every label carries the prefix ba_.
; Work memory (BA_BSS, 47686 bytes) overlays the graphics engine, which is dead once a text-mode movie has been chosen; the shell zeroes it before ba_start.
; 80x25 text mode, 256 user-defined glyphs per font bank (BAFP: 2 banks x 2 map pairs), fps from the file, PWM sound (-a FILE.SPK) or the melody inside the file.
; Data: 'BAFH' u16 nframes u16 fps u32 packedlen u32 rawlen, 274 B canonical-Huffman code lengths, MSB-first bitstream (literals / LZSS matches, 8191 window) that
;       decodes to font[4096] beep[nframes*2] frame records; 'BAFP' = the same with dual-bank font records; 'N4wH' = BAFH signed: file bytes 4..1023 XOR 'Swan@0x557'.
;   records, per frame: u8 nfont, nfont x (u8 slot + 16B glyph), u8 mode; mode 0 = 250B invmap + 2000 glyph bytes; else u16 n, bitmap ceil(n/8), n x (u8 gap|FF+u16 abs, u8 glyph)
; Default: depack the whole stream into XMS and play raw.  -s: packed resident in XMS, decoded on the fly (about half the memory; chosen automatically when the movie
; does not fit).  Needs XMS (HIMEM.SYS); EMM386 works.

ba_WINSZ   equ     20864           ; trimmed again (audload+catchup); min 16655
                                ; (min = 8191 hist + 8192 ahead + 272 margin)
ba_HIST    equ     8192
ba_IOSZ    equ     2048
ba_FBSZ    equ     8672            ; 2 + 17*510 BAFP loads/frame (far segment)
ba_AHEAD   equ     11500           ; max frame record (needs 8191+AHEAD+272<=WINSZ)



ba_start:                                       ; entered from ba_launch (shell): command line parsed, names and options copied, work memory cleared
        cld
        mov     ax, cs
        add     ax, 1000h               ; far font buffers: 64K past PSP
        mov     [ba_fbseg], ax
        add     ax, (2*ba_FBSZ+15)/16
        mov     [ba_rgseg], ax          ; DMPLAY: the ring's disk buffer follows the font buffers, then (sound) the 64 KB sound ring and its staging area.
        add     ax, ba_RGCH/16 + 2      ; (the shipped BIGPERF build put the sound ring on top of the font-record buffers: the glyph records of a frame were played as sound and
        mov     [ba_audbase], ax        ;  the sound decoder overwrote the glyph records - wrong glyphs and sound off with a sound track)
        cmp     ax, [2]                 ; PSP top-of-memory check
        jbe     .noarg
        mov     dx, msg_nomem
        jmp     ba_errout
.noarg:
        cmp     byte [ba_datname], 0       ; no FILE given -> help
        je      ba_help
        mov     dx, ba_datname             ; open data file
        mov     ax, 3D00h
        int     21h
        jc      ba_nofile
        mov     [ba_fh], ax

        mov     bx, ax                  ; header
        mov     cx, 16
        mov     dx, ba_hdr
        mov     ah, 3Fh
        int     21h
        cmp     word [ba_hdr], 0x344E
        jne     .nbab
        cmp     word [ba_hdr+2], 0x4877      ; N4wH = signed BAFH only
        jne     ba_nofile
        mov     si, ba_hdr+4               ; de-XOR header bytes 4..15 (phase 4)
        mov     bx, ba_wmkey+4
        mov     cx, 12
.hdx:   mov     al, [bx]
        xor     [si], al
        inc     si
        inc     bx
        cmp     bx, ba_wmkey+10
        jb      .hnk
        mov     bx, ba_wmkey
.hnk:   loop    .hdx
        mov     word [ba_xorleft], 1008    ; de-XOR rest of first 1024 file bytes
        mov     word [ba_xptr], ba_wmkey+6    ; file offset 16 -> key phase 6
        jmp     .mgok
.nbab:  cmp     word [ba_hdr], 0x4142
        jne     ba_nofile
        cmp     word [ba_hdr+2], 0x4846
        je      .mgok
        cmp     word [ba_hdr+2], 0x5046
        jne     ba_nofile
        mov     byte [ba_pflag], 1         ; 512-slot dual-font records
        ; SR3: Select A (bits 3:2) = map for attr bit3=1 = bank B;
        ;      Select B (bits 1:0) = map for attr bit3=0 = bank A.
        ; pair (0,1): A=map1 B=map0 -> 04h; pair (2,3): A=3 B=2 -> 0Eh
        mov     word [ba_sr3t], 0E04h
.mgok:
        mov     ax, [ba_hdr+4]             ; prefix = font + nframes*2
        shl     ax, 1
        add     ax, 4096
        cmp     byte [ba_pflag], 0
        je      .pf1
        add     ax, 4096                ; BAFP: 8192 B initial font
.pf1:
        mov     [ba_preflen], ax
        mov     ax, [ba_hdr+4]
        mov     [ba_nframes], ax
        mov     cx, [ba_hdr+6]             ; fps -> PIT divisor = 1193182/fps
        cmp     cx, 19                  ; fps<19: divisor >65535 would fault
        jb      ba_nofile                  ; (such files are audio-clock only)
        mov     dx, 0012h
        mov     ax, 34DEh
        div     cx
        mov     [ba_fpsdiv], ax
        mov     bx, [ba_fh]                ; code lengths (all formats are S2)
        mov     cx, 274
        mov     dx, ba_iobuf
        mov     ah, 3Fh
        int     21h
        mov     cx, 274                 ; N4wH: codelens sit in the XOR'd
        call    ba_dexor                   ; first KB (no-op when unsigned)
        call    ba_hbuild
        cmp     byte [ba_aflag], 0
        je      .noaud
        call    ba_audinit                 ; open+parse SPKA; failure -> silent
.noaud:

        ; ---- XMS: detect, get entry, alloc raw-size KB ----
        mov     ax, 4300h
        int     2Fh
        cmp     al, 80h
        jne     ba_noxms
        mov     ax, 4310h
        int     2Fh
        mov     [ba_xmsentry], bx
        mov     [ba_xmsentry+2], es
        push    cs
        pop     es              ; int 2F/4310 clobbered ES
        ; ---- memory policy (DMPLAY 1.1) ----
        ; Unpack the whole movie into memory (no disk during playback) when it fits - or when -m KB is given and it fits in that.  Otherwise (or with -s) the PACKED movie is
        ; streamed from the disk through a ring in extended memory of as much memory as there is (less the sound track, which is kept in memory), refilled in idle time.
        mov     ah, 08h
        call    far [ba_xmsentry]
        mov     [ba_xmsfree], ax                ; the largest free block (KB)
        mov     word [ba_needkb], 8             ; (what the report says when there is nothing)
        cmp     ax, 4
        jbe     ba_noxms
        sub     ax, 2                           ; HIMEM must not be asked for more than it has: leave 2 KB
        mov     bx, [ba_mem_kb]                 ; -m KB (0: everything)
        test    bx, bx
        jz      .bud
        cmp     bx, ax
        jae     .bud
        mov     ax, bx
.bud:   mov     [ba_budget], ax
        xor     di, di                          ; DI = KB the sound track needs in XMS (0: none)
        cmp     byte [ba_aflag], 0
        je      .na
        mov     ax, [ba_adleft]
        mov     dx, [ba_adleft+2]
        add     ax, 1023
        adc     dx, 0
        mov     cx, 10
.ak:    shr     dx, 1
        rcr     ax, 1
        loop    .ak
        inc     ax
        mov     di, ax
.na:    mov     [ba_audkb], di
        mov     ax, [ba_hdr+12]                 ; the unpacked movie in KB (+1)
        mov     dx, [ba_hdr+14]
        add     ax, 1023
        adc     dx, 0
        mov     cx, 10
.rk:    shr     dx, 1
        rcr     ax, 1
        loop    .rk
        test    dx, dx
        jnz     .ring                           ; more than 64 MB: stream
        inc     ax
        mov     [ba_needkb], ax
        cmp     byte [ba_sopt], 0               ; -s: stream
        jne     .ring
        add     ax, di
        jc      .ring
        cmp     ax, [ba_budget]
        ja      .ring
        mov     ax, [ba_needkb]
        jmp     .alloc                          ; unpacked: it fits
.ring:  mov     ax, [ba_hdr+8]                  ; the ring: no bigger than the packed movie (+ slack), no bigger than the memory, sound track excluded
        mov     dx, [ba_hdr+10]
        add     ax, 1023
        adc     dx, 0
        mov     cx, 10
.pk:    shr     dx, 1
        rcr     ax, 1
        loop    .pk
        test    dx, dx
        jz      .pkok
        mov     ax, 0FFFFh
.pkok:  add     ax, 8
        jnc     .pk2
        mov     ax, 0FFFFh
.pk2:   mov     bx, ax                          ; BX = packed KB + slack
        mov     ax, [ba_budget]
        sub     ax, [ba_audkb]
        jnc     .avl
        xor     ax, ax
.avl:   cmp     ax, 32                          ; no room for the sound track as well: it will be read from the disk, the ring gets all
        jae     .rmin
        mov     ax, [ba_budget]
.rmin:  cmp     ax, bx
        jbe     .rsz
        mov     ax, bx
.rsz:   and     ax, 0FFFCh                      ; whole 4 KB chunks
        cmp     ax, 8
        jae     .rok
        mov     word [ba_needkb], 8      ; (the least a ring can work with)
        jmp     ba_noxms
.rok:   mov     [ba_needkb], ax
        mov     byte [ba_memsave], 1            ; (the text engine's "packed stream in XMS" decoder, fed from the ring)
        mov     byte [ba_ringmode], 1
.alloc: mov     ax, [ba_needkb]
        mov     dx, ax
        mov     ah, 09h
        call    far [ba_xmsentry]
        or      ax, ax
        jnz     .got
        cmp     byte [ba_ringmode], 0           ; refused (fragmented / reserved XMS): the ring asks for a little less
        je      ba_noxms
        mov     ax, [ba_needkb]
        mov     dx, ax
        shr     dx, 4
        cmp     dx, 16
        jae     .sh
        mov     dx, 16
.sh:    sub     ax, dx
        and     ax, 0FFFCh
        cmp     ax, 8
        jb      ba_noxms
        mov     [ba_needkb], ax
        jmp     .alloc
.got:   mov     [ba_xmshandle], dx
        cmp     byte [ba_ringmode], 0
        je      .norg
        movzx   eax, word [ba_needkb]           ; the ring's size in bytes
        shl     eax, 10
        mov     [ba_rg_sz], eax
.norg:

        ; ---- loading screen (Touhou style) ----
        call    ba_vidinit
        call    ba_kanjiup
        call    ba_drawload
        mov     cx, 15                  ; step = total/15
        mov     bx, 12
        cmp     byte [ba_memsave], 0
        je      .lsel
        mov     bx, 8
.lsel:  mov     dx, [ba_hdr+bx+2]
        mov     ax, [ba_hdr+bx]
        cmp     byte [ba_ringmode], 0
        je      .lgo
        mov     ax, [ba_rg_sz]          ; ring: the progress is the ring being filled
        mov     dx, [ba_rg_sz+2]
.lgo:   push    ax
        mov     ax, dx
        xor     dx, dx
        div     cx
        mov     [ba_lstep+2], ax
        pop     ax
        div     cx
        mov     [ba_lstep], ax
        mov     ax, [ba_lstep]
        mov     [ba_lnext], ax
        mov     ax, [ba_lstep+2]
        mov     [ba_lnext+2], ax
        mov     byte [ba_curlet], 0
        ; ---- load + LZSS depack into XMS ----
        cmp     byte [ba_memsave], 0
        je      .fullload
.mscopy:                                ; ring (streaming): fill the ring in XMS from the file; the rest is read during playback in idle time
        call    ba_rg_init
.rgl:   call    ba_rg_fill1
        jc      .rgd
        call    ba_progress
        jmp     .rgl
.rgd:
.lrest2: cmp    byte [ba_curlet], 15
        jae     .lok2
        call    ba_lightone
        jmp     .lrest2
.lok2:  jmp     ba_loadend
.fullload:
        mov     di, ba_window
        mov     ax, [ba_hdr+12]
        mov     [ba_rleft], ax
        mov     ax, [ba_hdr+14]
        mov     [ba_rleft+2], ax
        mov     word [ba_iofill], ba_iobuf    ; force first refill
.hload:                                 ; BAFH depack-all
        mov     word [ba_hcur], ba_iobuf
        mov     word [ba_hbvec], ba_hbv_file
        mov     byte [ba_hbleft], 0
.hdl:   mov     ax, [ba_rleft]
        or      ax, [ba_rleft+2]
        jz      .ddone
        mov     si, ba_hsymtbl
        call    ba_hdec                    ; ax = symbol
        cmp     ax, 256
        jae     .hmat
        stosb                           ; literal
        sub     word [ba_rleft], 1
        sbb     word [ba_rleft+2], 0
        jmp     .hsl
.hmat:  sub     ax, 253                 ; len 3..265
        push    ax
        call    ba_hoff                    ; bx = offset
        pop     cx
        mov     si, di
        sub     si, bx
        sub     [ba_rleft], cx
        sbb     word [ba_rleft+2], 0
        rep movsb
.hsl:   cmp     di, ba_window + ba_WINSZ - 272
        jb      .hdl
        call    ba_flushwin
        jmp     .hdl
.ddone: mov     cx, di                  ; flush tail (pad to even)
        sub     cx, ba_window
        inc     cx
        and     cx, 0FFFEh
        call    ba_xmsput
.lrest: cmp     byte [ba_curlet], 15
        jae     .lok
        call    ba_lightone
        jmp     .lrest
.lok:
ba_loadend:
        cmp     byte [ba_ringmode], 0
        je      .cls
        cmp     byte [ba_rg_eof], 0
        je      .nocls                  ; the ring is fed from this file during playback
.cls:   mov     bx, [ba_fh]
        mov     ah, 3Eh
        int     21h
.nocls:
        mov     word [ba_rg_ch], ba_RGPLAY      ; playback: small reads
        cmp     byte [ba_aflag], 0         ; audio -> XMS: no floppy reads
        je      .noal                   ; during playback (real-HW stalls)
        call    ba_audload
.noal:

ba_stream_state:
        ; ---- playback stream state ----
        xor     ax, ax
        mov     [ba_xoff], ax
        mov     [ba_xoff+2], ax
        mov     word [ba_winpos], ba_window
        mov     word [ba_winfill], ba_window
        mov     word [ba_wdec], ba_window
        mov     ax, [ba_hdr+12]
        mov     [ba_rleft], ax
        mov     ax, [ba_hdr+14]
        mov     [ba_rleft+2], ax
        mov     ax, [ba_hdr+8]
        mov     [ba_prleft], ax
        mov     ax, [ba_hdr+10]
        mov     [ba_prleft+2], ax
        mov     ax, ba_iobuf
        mov     [ba_ppos], ax
        mov     [ba_pfill], ax
        mov     word [ba_hbvec], ba_hbv_xms   ; -s: bit state + XMS byte source
        mov     byte [ba_hbleft], 0
        cmp     byte [ba_pflag], 0
        jne     .prefp
        cmp     byte [ba_memsave], 0
        jne     .prefms
        mov     cx, 4096                ; default: prefix from XMS
        mov     dx, ba_fontbuf
        call    ba_xmspull
        mov     cx, [ba_hdr+4]
        shl     cx, 1
        mov     dx, ba_beepbuf
        call    ba_xmspull
        mov     ax, [ba_preflen]
        sub     [ba_rleft], ax
        sbb     word [ba_rleft+2], 0
        jmp     .prefok
.prefms:                                ; -s: via live decoder
        mov     cx, 4096
        mov     dx, ba_fontbuf
        call    ba_prefpull
        mov     cx, [ba_hdr+4]
        shl     cx, 1
        mov     dx, ba_beepbuf
        call    ba_prefpull
.prefok:
        ; ---- clear loading screen, switch to the video font ----
        call    ba_clrscr
        call    ba_loadfont
        mov     word [ba_lfbase], 2000h
        call    ba_loadfont
        mov     word [ba_lfbase], 0
        jmp     .fontok
.prefp:                                 ; BAFP: 2 banks x 2 map pairs
        call    ba_clrscr
        mov     cx, 4096                ; bank A -> maps 0 and 2
        mov     dx, ba_fontbuf
        call    ba_prefxp
        mov     word [ba_lfbase], 0
        call    ba_loadfont
        mov     word [ba_lfbase], 8000h
        call    ba_loadfont
        mov     cx, 4096                ; bank B -> maps 1 and 3
        mov     dx, ba_fontbuf
        call    ba_prefxp
        mov     word [ba_lfbase], 4000h
        call    ba_loadfont
        mov     word [ba_lfbase], 0C000h
        call    ba_loadfont
        mov     word [ba_lfbase], 0
        mov     cx, [ba_hdr+4]
        shl     cx, 1
        mov     dx, ba_beepbuf
        call    ba_prefxp
        cmp     byte [ba_memsave], 0
        jne     .pdac
        mov     ax, [ba_preflen]
        sub     [ba_rleft], ax
        sbb     word [ba_rleft+2], 0
.pdac:  mov     dx, 3C8h                ; DAC: color 07h -> white
        mov     al, 07h
        out     dx, al
        inc     dx
        mov     al, 3Fh
        out     dx, al
        out     dx, al
        out     dx, al
        mov     dx, 3C8h                ; color 38h -> black
        mov     al, 38h
        out     dx, al
        inc     dx
        xor     al, al
        out     dx, al
        out     dx, al
        out     dx, al
.fontok:
        xor     ax, ax                  ; empty font-record buffers
        push    es
        mov     es, [ba_fbseg]
        mov     [es:0], ax
        mov     [es:ba_FBSZ], ax
        pop     es


        ; ---- audio ring prefill (foreground, before the clock starts) ----
        cmp     byte [ba_aflag], 0
        je      .npf
        mov     cx, 31                  ; 31 x 2048-sample slices ~ full ring
.pf:    push    cx
        call    ba_audsvc
        pop     cx
        loop    .pf
.npf:
        ; ---- frame timer ----
        mov     ax, 3508h
        int     21h
        mov     [ba_oldvec], bx
        mov     [ba_oldvec+2], es
        push    cs
        pop     es                      ; ES = DS invariant from here on
        cmp     byte [ba_aflag], 0
        jne     .atimer
        mov     dx, ba_int8h
        mov     ax, 2508h
        int     21h
        cli
        mov     al, 36h
        out     43h, al
        mov     ax, [ba_fpsdiv]
        out     40h, al
        mov     al, ah
        out     40h, al
        sti
        jmp     .tdone
.atimer:                                ; PWM clock drives audio AND frames
        mov     dx, ba_int8a
        mov     ax, 2508h
        int     21h
        mov     ax, [ba_frmirq]
        mov     [ba_fcnt], ax
        cli
        in      al, 61h
        or      al, 3                   ; gate + speaker data on
        out     61h, al
        mov     al, 90h                 ; ch2 LSB only, mode 0 (one-shot DAC)
        out     43h, al
        mov     al, [ba_curpwm]
        out     42h, al
        mov     al, 34h                 ; ch0 mode 2 at rate*K
        out     43h, al
        mov     ax, [ba_apit]
        out     40h, al
        mov     al, ah
        out     40h, al
        sti
.tdone:

; =============== main loop ===============
ba_mainloop:
        mov     ax, [ba_tick]
.wt:    hlt
        cmp     ax, [ba_tick]
        je      .wt
        mov     ax, [ba_tick]              ; catch-up: when >=2 frames behind,
        sub     ax, [ba_frame]             ; skip vsync waits this frame
        mov     byte [ba_skipvs], 0
        cmp     ax, 2
        jb      .nolag
        mov     byte [ba_skipvs], 1
.nolag:

        ; speaker for this frame
        cmp     byte [ba_aflag], 0         ; PWM track replaces the melody
        jne     .snd_done
        cmp     byte [ba_muted], 0         ; M = mute toggle
        jne     .snd_done
        mov     bx, [ba_frame]
        shl     bx, 1
        mov     ax, [ba_beepbuf+bx]
        cmp     ax, [ba_lastdiv]
        je      .snd_done
        mov     [ba_lastdiv], ax
        or      ax, ax
        jnz     .tone
        in      al, 61h
        and     al, 0FCh
        out     61h, al
        jmp     .snd_done
.tone:  push    ax
        mov     al, 0B6h
        out     43h, al
        pop     ax
        out     42h, al
        mov     al, ah
        out     42h, al
        in      al, 61h
        or      al, 03h
        out     61h, al
.snd_done:
        call    ba_audsvc                  ; one ADPCM slice if ring has room

        cmp     byte [ba_memsave], 0
        je      .ens0
        call    ba_ensure_h
        jmp     .ens1
.ens0:  call    ba_ensure
.ens1:
        mov     si, [ba_winpos]
        cmp     byte [ba_pflag], 0
        jne     .pfr
        lodsb                           ; nfont -> copy records to cur buffer
        mov     di, [ba_fpcur]
        xor     ah, ah
        push    es
        mov     es, [ba_fbseg]
        stosw
        mov     cx, ax                  ; cx = n, ax = 17n
        shl     ax, 4
        add     ax, cx
        mov     cx, ax
        rep movsb
        pop     es
        call    ba_applyfonts
        jmp     .fdone
.pfr:   mov     di, [ba_fpcur]             ; BAFP: copy [nA][recs][nB][recs]
        push    es
        mov     es, [ba_fbseg]
        mov     dx, 2
.pfg:   lodsb
        stosb
        mov     cl, al
        xor     ch, ch
        mov     ax, cx
        shl     ax, 4
        add     ax, cx
        mov     cx, ax
        rep movsb
        dec     dx
        jnz     .pfg
        pop     es
        call    ba_applyfp
.fdone: lodsb                           ; mode -> decode into shadowbuf
        cmp     byte [ba_pflag], 0
        jne     .pmode
        or      al, al
        jnz     .gaps
        mov     di, ba_shadowbuf+1         ; raw: 250B invmap -> attr bytes
        mov     cx, 250
.rx:    lodsb
        mov     dl, al
        push    cx
        mov     cx, 8
.rb:    shl     dl, 1
        sbb     al, al
        xor     al, 0Fh                 ; 0Fh normal / 0F0h inverted
        mov     [di], al
        inc     di
        inc     di
        loop    .rb
        pop     cx
        loop    .rx
        mov     di, ba_shadowbuf           ; then 2000 glyph codes
        mov     cx, 2000
.rg:    lodsb
        mov     [di], al
        inc     di
        inc     di
        loop    .rg
        jmp     .pdone
.jpd0:  jmp     .pdone
.gaps:  lodsw                           ; n records
        mov     cx, ax
        jcxz    .jpd0
        mov     bp, si                  ; bitmap ptr (ceil(n/8) bytes)
        add     ax, 7
        shr     ax, 3
        add     si, ax                  ; si -> records
        xor     dh, dh                  ; bitmap bits left
        mov     bx, 0FFFFh              ; prev addr = -1
.rec:   lodsb
        cmp     al, 0FFh
        jne     .rel
        lodsw                           ; absolute
        mov     bx, ax
        jmp     .bit
.rel:   xor     ah, ah
        add     ax, bx
        inc     ax
        mov     bx, ax
.bit:   dec     dh
        jns     .have
        mov     dl, [bp]
        inc     bp
        mov     dh, 7
.have:  shl     dl, 1
        sbb     ah, ah
        xor     ah, 0Fh                 ; attr 0Fh / 0F0h
        lodsb                           ; glyph
        mov     di, bx
        add     di, bx
        mov     [ba_shadowbuf+di], ax      ; char + attr in one word write
        loop    .rec
        jmp     .pdone
.pmode: or      al, al
        jnz     .pgaps
        mov     bp, si                  ; P raw: inv@bp, bank@bp+250
        add     si, 500                 ; -> 2000 slot-low bytes
        mov     di, ba_shadowbuf+1
        mov     cx, 250
.qrx:   mov     al, [bp]
        mov     ah, [bp+250]
        inc     bp
        push    cx
        mov     cx, 8
.qrb:   xor     bx, bx
        shl     al, 1
        rcl     bx, 1
        shl     ah, 1
        rcl     bx, 1                   ; bx = inv*2+bank
        mov     dl, [ba_attr4+bx]
        mov     [di], dl
        inc     di
        inc     di
        loop    .qrb
        pop     cx
        loop    .qrx
        mov     di, ba_shadowbuf
        mov     cx, 2000
.qrg:   lodsb
        mov     [di], al
        inc     di
        inc     di
        loop    .qrg
        jmp     .pdone
.jpd1:  jmp     .pdone
.pgaps: lodsw                           ; n records
        mov     cx, ax
        jcxz    .jpd1
        mov     bp, si                  ; inv bitmap
        add     ax, 7
        shr     ax, 3
        mov     di, si
        add     di, ax
        mov     [ba_bkptr], di             ; bank bitmap
        add     si, ax
        add     si, ax                  ; -> records
        xor     dh, dh
        mov     byte [ba_bkleft], 0
        mov     bx, 0FFFFh
.qrec:  lodsb
        cmp     al, 0FFh
        jne     .qrel
        lodsw
        mov     bx, ax
        jmp     .qbit
.qrel:  xor     ah, ah
        add     ax, bx
        inc     ax
        mov     bx, ax
.qbit:  dec     dh
        jns     .qh1
        mov     dl, [bp]
        inc     bp
        mov     dh, 7
.qh1:   xor     ah, ah
        shl     dl, 1
        rcl     ah, 1                   ; inv bit
        dec     byte [ba_bkleft]
        jns     .qh2
        push    bx
        mov     bx, [ba_bkptr]
        mov     al, [bx]
        mov     [ba_bkcur], al
        inc     bx
        mov     [ba_bkptr], bx
        pop     bx
        mov     byte [ba_bkleft], 7
.qh2:   shl     byte [ba_bkcur], 1
        rcl     ah, 1                   ; ah = inv*2+bank
        push    bx
        mov     bl, ah
        xor     bh, bh
        mov     ah, [ba_attr4+bx]
        pop     bx
        lodsb                           ; slot low
        mov     di, bx
        add     di, bx
        mov     [ba_shadowbuf+di], ax
        loop    .qrec
.pdone: mov     [ba_winpos], si
        ; ---- blit shadow -> back page, flip at next vblank ----
        push    es
        mov     ax, 0B800h
        mov     es, ax
        mov     di, [ba_backoff]
        mov     si, ba_shadowbuf
        mov     cx, 2000
        rep movsw
        pop     es
        mov     dx, 3DAh                ; wait until ACTIVE display first
        cmp     byte [ba_skipvs], 0
        jne     .nv1                    ; catching up: no waits this frame
.vs1:   in      al, dx
        test    al, 08h
        jnz     .vs1
.nv1:   mov     bx, [ba_backoff]           ; program start addr mid-frame:
        shr     bx, 1                   ; it latches at the NEXT vretrace,
        mov     dx, 3D4h                ; same refresh the font flips below
        mov     al, 0Ch
        mov     ah, bh
        out     dx, ax
        mov     al, 0Dh
        mov     ah, bl
        out     dx, ax
        mov     dx, 3DAh                ; now wait for retrace start
        cmp     byte [ba_skipvs], 0
        jne     .nv2
.vs2:   in      al, dx
        test    al, 08h
        jz      .vs2
.nv2:
        mov     bl, [ba_bankinact]         ; font bank flip during blank
        xor     bh, bh
        mov     ah, [ba_sr3t+bx]
        mov     al, 03h
        mov     dx, 3C4h
        out     dx, ax
        xor     word [ba_backoff], 1000h
        xor     byte [ba_bankinact], 1
        mov     ax, [ba_fpcur]
        xchg    ax, [ba_fpprev]
        mov     [ba_fpcur], ax

        inc     word [ba_frame]
        mov     ax, [ba_frame]
        cmp     ax, [ba_nframes]
        jae     ba_done
        call    ba_rg_tick              ; DMPLAY: the frame is on the screen: one small disk read to keep the ring full, only when on time (a whole frame period is left)

        mov     ah, 01h                 ; keys: ESC quit, M mute, SPACE pause
        int     16h
        jz      ba_mainloop
        mov     ah, 00h
        int     16h
        cmp     al, 27
        je      ba_done
        or      al, 20h
        cmp     al, 'm'
        jne     .notm
        call    ba_mutetog
        jmp     ba_mainloop
.notm:  cmp     al, ' '
        jne     ba_mainloop
        call    ba_pausnd                  ; pause: silence + freeze
.pwait: mov     ah, 00h
        int     16h
        cmp     al, 27
        je      ba_done
        or      al, 20h
        cmp     al, 'm'
        jne     .pchk
        call    ba_mutetog
        jmp     .pwait
.pchk:  cmp     al, ' '
        jne     .pwait
        call    ba_ressnd                  ; resume
        jmp     ba_mainloop

ba_done:
        cmp     byte [ba_ringmode], 0
        je      .nrg
        mov     bx, [ba_fh]             ; the movie file stayed open for the ring
        mov     ah, 3Eh
        int     21h
.nrg:
        in      al, 61h                 ; speaker off
        and     al, 0FCh
        out     61h, al
        cmp     byte [ba_aflag], 0
        je      .norest
        mov     al, 0B6h                ; ch2 back to mode 3
        out     43h, al
        xor     al, al
        out     42h, al
        out     42h, al
        cmp     byte [ba_a2x], 0           ; file already closed by audload
        jne     .fh2
        mov     bx, [ba_afh]               ; close audio file
        mov     ah, 3Eh
        int     21h
.fh2:   mov     dx, [ba_ah2]               ; free the audio XMS block
        or      dx, dx
        jz      .norest
        mov     ah, 0Ah
        call    far [ba_xmsentry]
.norest:
        cli                             ; PIT back to 18.2 Hz
        mov     al, 36h
        out     43h, al
        xor     al, al
        out     40h, al
        out     40h, al
        sti
        lds     dx, [ba_oldvec]
        mov     ax, 2508h
        int     21h
        push    cs
        pop     ds
        mov     dx, [ba_xmshandle]         ; free XMS
        mov     ah, 0Ah
        call    far [ba_xmsentry]
        mov     ax, 0003h
        int     10h
        mov     ax, 4C00h
        int     21h

ba_nofile: mov     dx, msg_movie_bad
        jmp     ba_errout
ba_help:   mov     dx, msg_usage
        jmp     ba_errout
ba_noxms:  mov     dx, ba_msgxms
        mov     ah, 09h
        int     21h
        mov     ax, 0003h               ; (the loading screen may be up)
        int     10h
        mov     dx, msg_xms_found
        mov     ah, 09h
        int     21h
        movzx   eax, word [ba_xmsfree]
        call    fe_print_dec
        mov     dx, msg_xms_need
        mov     ah, 09h
        int     21h
        movzx   eax, word [ba_needkb]
        call    fe_print_dec
        mov     dx, msg_xms_end
ba_errout: mov     ah, 09h
        int     21h
        mov     ax, 4C01h
        int     21h


; ---- load-phase iobuf refill (GETB slow path); preserves all but SI ----
ba_refill_io:
        push    ax
        push    bx
        push    cx
        push    dx
        mov     bx, [ba_fh]
        mov     cx, ba_IOSZ
        mov     dx, ba_iobuf
        mov     ah, 3Fh
        int     21h
        mov     cx, ax
        call    ba_dexor
        add     ax, ba_iobuf
        mov     [ba_iofill], ax
        mov     si, ba_iobuf
        pop     dx
        pop     cx
        pop     bx
        pop     ax
        ret

; ---- de-XOR first 1008 packed bytes in iobuf (N4wS only); CX = bytes read
ba_dexor:  cmp     word [ba_xorleft], 0
        je      .no
        push    ax
        push    bx
        push    cx
        push    si
        mov     si, ba_iobuf
        mov     bx, [ba_xptr]
        cmp     cx, [ba_xorleft]
        jbe     .cnt
        mov     cx, [ba_xorleft]
.cnt:   sub     [ba_xorleft], cx
        jcxz    .fin
.go:    mov     al, [bx]
        xor     [si], al
        inc     si
        inc     bx
        cmp     bx, ba_wmkey+10
        jb      .nw
        mov     bx, ba_wmkey
.nw:    loop    .go
.fin:   mov     [ba_xptr], bx
        pop     si
        pop     cx
        pop     bx
        pop     ax
.no:    ret

; ---- flush window front to XMS, keep HIST bytes of history ----
ba_flushwin:
        push    ax
        push    bx
        push    cx
        push    dx
        push    si
        mov     cx, di
        sub     cx, ba_window + ba_HIST
        and     cx, 0FFFEh               ; even length
        jcxz    .no
        call    ba_xmsput
        call    ba_progress
        push    di
        mov     si, ba_window
        add     si, cx
        mov     ax, di
        sub     ax, si
        push    cx
        mov     cx, ax
        mov     di, ba_window
        rep movsb                        ; slide history down
        pop     cx
        pop     di
        sub     di, cx
.no:    pop     si
        pop     dx
        pop     cx
        pop     bx
        pop     ax
        ret

; ---- copy CX bytes iobuf/window -> XMS at [xoff]; advances xoff ----
ba_xmsput2:
        mov     word [ba_emb_srco], ba_iobuf
        jmp     short ba_xmsputc
ba_xmsput: mov     word [ba_emb_srco], ba_window
ba_xmsputc:
        mov     [ba_emb_len], cx
        mov     word [ba_emb_len+2], 0
        mov     word [ba_emb_srch], 0
        mov     [ba_emb_srco+2], cs
        mov     ax, [ba_xoff]
        mov     [ba_emb_dsto], ax
        mov     ax, [ba_xoff+2]
        mov     [ba_emb_dsto+2], ax
        mov     ax, [ba_xmshandle]
        mov     [ba_emb_dsth], ax
        push    si
        mov     si, ba_emb
        mov     ah, 0Bh
        call    far [ba_xmsentry]
        pop     si
        add     [ba_xoff], cx
        adc     word [ba_xoff+2], 0
        ret

; ---- pull CX bytes from XMS at [xoff] to DS:DX ----
ba_xmspull:
        mov     [ba_emb_len], cx
        mov     word [ba_emb_len+2], 0
        mov     ax, [ba_xmshandle]
        mov     [ba_emb_srch], ax
        mov     ax, [ba_xoff]
        mov     [ba_emb_srco], ax
        mov     ax, [ba_xoff+2]
        mov     [ba_emb_srco+2], ax
        mov     word [ba_emb_dsth], 0
        mov     [ba_emb_dsto], dx
        mov     [ba_emb_dsto+2], cs
        push    si
        mov     si, ba_emb
        mov     ah, 0Bh
        call    far [ba_xmsentry]
        pop     si
        add     [ba_xoff], cx
        adc     word [ba_xoff+2], 0
        ret

; ---- -s: copy CX decoded bytes from window to DS:DX ----
ba_prefpull:
        push    si
        push    di
        push    es
        push    ds
        pop     es
        mov     di, dx
.pp:    jcxz    .ppd
        call    ba_ensure_h
        mov     si, [ba_winpos]
        mov     ax, [ba_winfill]
        sub     ax, si
        jz      .ppd
        cmp     ax, cx
        jbe     .take
        mov     ax, cx
.take:  push    cx
        mov     cx, ax
        rep movsb
        pop     cx
        sub     cx, ax
        mov     [ba_winpos], si
        jmp     .pp
.ppd:   pop     es
        pop     di
        pop     si
        ret

; ---- sound controls ----
ba_mutetog:
        cmp     byte [ba_aflag], 0
        je      .bp
        xor     byte [ba_amuted], 1        ; PWM: hold duty, keep consuming
        ret
.bp:    xor     byte [ba_muted], 1
        cmp     byte [ba_muted], 0
        je      .un
        call    ba_spkoff
        ret
.un:    mov     word [ba_lastdiv], 0FFFFh
        ret
ba_pausnd: cmp     byte [ba_aflag], 0
        je      ba_spkoff
        mov     byte [ba_apaused], 1       ; freeze sample+frame clock; DC=silence
        ret
ba_ressnd: cmp     byte [ba_aflag], 0
        jne     .aw
        mov     word [ba_lastdiv], 0FFFFh  ; beep: force retune if unmuted
        ret
.aw:    mov     byte [ba_apaused], 0
        ret
ba_spkoff: push    ax
        in      al, 61h
        and     al, 0FCh
        out     61h, al
        pop     ax
        ret

; ---- play-phase iobuf refill from XMS (hbv_xms slow path) ----
ba_refill_p:
        push    cx
        push    dx
        push    si
        mov     cx, ba_IOSZ
        mov     ax, [ba_prleft+2]
        or      ax, ax
        jnz     .pull
        cmp     cx, [ba_prleft]
        jbe     .pull
        mov     cx, [ba_prleft]
        inc     cx
        and     cx, 0FFFEh
.pull:  cmp     byte [ba_ringmode], 0
        je      .src
        call    ba_rg_prepare           ; ring: make sure CX bytes are there (disk read when not), [xoff] = ring offset; CF: no data (truncated file)
        jc      .zero
.src:
        mov     [ba_emb_len], cx
        mov     word [ba_emb_len+2], 0
        mov     ax, [ba_xmshandle]
        mov     [ba_emb_srch], ax
        mov     ax, [ba_xoff]
        mov     [ba_emb_srco], ax
        mov     ax, [ba_xoff+2]
        mov     [ba_emb_srco+2], ax
        mov     word [ba_emb_dsth], 0
        mov     word [ba_emb_dsto], ba_iobuf
        mov     [ba_emb_dsto+2], cs
        mov     si, ba_emb
        mov     ah, 0Bh
        call    far [ba_xmsentry]
        add     [ba_xoff], cx
        adc     word [ba_xoff+2], 0
        cmp     byte [ba_ringmode], 0
        je      .nr
        add     [ba_rg_r], cx
        adc     word [ba_rg_r+2], 0
.nr:    sub     [ba_prleft], cx
        sbb     word [ba_prleft+2], 0
        jnc     .nc
        xor     ax, ax
        mov     [ba_prleft], ax
        mov     [ba_prleft+2], ax
.nc:    mov     word [ba_ppos], ba_iobuf
        add     cx, ba_iobuf
        mov     [ba_pfill], cx
        pop     si
        pop     dx
        pop     cx
        ret
.zero:  push    di                      ; the file ended early: zeros (the decoder then ends the movie by its own count)
        push    es
        push    ds
        pop     es
        mov     di, ba_iobuf
        mov     cx, ba_IOSZ
        xor     al, al
        rep stosb
        pop     es
        pop     di
        xor     ax, ax
        mov     [ba_prleft], ax
        mov     [ba_prleft+2], ax
        mov     word [ba_ppos], ba_iobuf
        mov     word [ba_pfill], ba_iobuf + ba_IOSZ
        pop     si
        pop     dx
        pop     cx
        ret

; ---- ring streaming of the packed stream (DMPLAY): the XMS block holds the part of the packed file between [rg_r] (decoded up to here) and [rg_w] (read from the file up to here) ----
ba_RGCH         equ 4096                ; the disk buffer (and the chunk while loading); during playback a chunk is 1 KB: a slow disk must not eat a frame period (divides the ring size)
ba_RGPLAY       equ 1024
ba_rg_init:
        xor     eax, eax
        mov     [ba_rg_w], eax
        mov     [ba_rg_r], eax
        mov     byte [ba_rg_eof], 0
        mov     ax, [ba_hdr+8]          ; packed bytes still to read from the file
        mov     [ba_rg_fleft], ax
        mov     ax, [ba_hdr+10]
        mov     [ba_rg_fleft+2], ax
        ret

ba_rg_fill1:                            ; (all registers kept, CF = result)
        pushad
        call    ba_rg_fill0
        popad
        ret
ba_rg_fill0:                            ; one chunk from the file into the ring; CF set when nothing was added (ring full or file finished)
        cmp     byte [ba_rg_eof], 0
        jne     .no
        mov     eax, [ba_rg_w]
        sub     eax, [ba_rg_r]
        movzx   edx, word [ba_rg_ch]
        add     eax, edx
        cmp     eax, [ba_rg_sz]
        ja      .no
        mov     cx, [ba_rg_ch]
        cmp     word [ba_rg_fleft+2], 0
        jne     .rd
        cmp     cx, [ba_rg_fleft]
        jbe     .rd
        mov     cx, [ba_rg_fleft]
        test    cx, cx
        jz      .eof
.rd:    mov     [ba_rg_want], cx        ; DOS may return less than asked (redirectors, some drivers): read on until the chunk is full, so that chunks stay 4 KB aligned in the ring
        mov     word [ba_rg_got], 0
.rl:    pushad
        mov     cx, [ba_rg_want]
        sub     cx, [ba_rg_got]
        mov     dx, [ba_rg_got]
        mov     bx, [ba_fh]
        push    ds
        push    es
        mov     ax, [ba_rgseg]
        mov     ds, ax
        mov     ah, 3Fh
        int     21h
        pop     es
        pop     ds
        cld
        mov     [ba_rg_ax], ax
        setc    byte [ba_rg_cf]
        popad
        cmp     byte [ba_rg_cf], 0
        jne     .rdone
        mov     ax, [ba_rg_ax]
        or      ax, ax
        jz      .rdone
        add     [ba_rg_got], ax
        mov     ax, [ba_rg_got]
        cmp     ax, [ba_rg_want]
        jb      .rl
.rdone: mov     cx, [ba_rg_got]
        test    cx, cx
        jz      .eof
        sub     [ba_rg_fleft], cx
        sbb     word [ba_rg_fleft+2], 0
        call    ba_dexor_far            ; N4wH: de-XOR the signed first KB (CX bytes at the start of the buffer)
        test    cx, 1
        jz      .ev
        push    es                      ; odd length (end of file): pad with a zero byte
        mov     es, [ba_rgseg]
        mov     bx, cx
        mov     byte [es:bx], 0
        pop     es
        inc     cx
.ev:    mov     eax, [ba_rg_w]          ; ring offset = w mod size
        xor     edx, edx
        mov     ebx, [ba_rg_sz]
        div     ebx
        mov     [ba_emb_dsto], edx
        mov     [ba_emb_len], cx
        mov     word [ba_emb_len+2], 0
        mov     word [ba_emb_srch], 0
        mov     word [ba_emb_srco], 0
        mov     ax, [ba_rgseg]
        mov     [ba_emb_srco+2], ax
        mov     ax, [ba_xmshandle]
        mov     [ba_emb_dsth], ax
        push    si
        mov     si, ba_emb
        mov     ah, 0Bh
        call    far [ba_xmsentry]
        pop     si
        movzx   eax, cx
        add     [ba_rg_w], eax
        add     [ba_xoff], eax          ; (the loading screen measures its progress with xoff)
        mov     ax, [ba_rg_fleft]
        or      ax, [ba_rg_fleft+2]
        jnz     .more
        mov     byte [ba_rg_eof], 1
.more:  clc
        ret
.eof:   mov     byte [ba_rg_eof], 1
.no:    stc
        ret

ba_rg_tick:                             ; once per frame, right after the flip: top the ring up by one small chunk. When a read made the player late (the clock moved on during
        cmp     byte [ba_ringmode], 0   ; the read) the disk is left alone for 16 frames: a late frame is flipped without vsync waits, which shows as wrong glyphs on the edges
        je      .x
        cmp     byte [ba_rg_eof], 0
        jne     .x
        cmp     byte [ba_rg_hold], 0
        je      .go
        dec     byte [ba_rg_hold]
        ret
.go:    mov     ax, [ba_tick]           ; behind schedule already: no disk now
        cmp     ax, [ba_frame]
        jne     .x
        pushfd
        push    es
        call    ba_rg_fill1
        pop     es
        popfd
        cld
        mov     ax, [ba_tick]
        cmp     ax, [ba_frame]
        je      .x
        mov     byte [ba_rg_hold], 16
.x:     ret

ba_rg_prepare:                          ; CX = bytes wanted: read from the file until they are in the ring; [xoff] := ring offset of the read position; CF set when there are none
.wait:  mov     eax, [ba_rg_w]
        sub     eax, [ba_rg_r]
        movzx   edx, cx
        cmp     eax, edx
        jae     .ok
        push    cx
        call    ba_rg_fill1
        pop     cx
        jnc     .wait
        mov     eax, [ba_rg_w]          ; nothing more will come
        sub     eax, [ba_rg_r]
        and     ax, 0FFFEh
        jz      .none
        mov     cx, ax
.ok:    mov     eax, [ba_rg_r]
        xor     edx, edx
        mov     ebx, [ba_rg_sz]
        div     ebx
        mov     [ba_xoff], edx
        clc
        ret
.none:  stc
        ret

ba_dexor_far:                           ; like ba_dexor, for CX bytes at the start of the ring buffer segment
        cmp     word [ba_xorleft], 0
        je      .no
        push    ax
        push    bx
        push    cx
        push    si
        push    es
        mov     es, [ba_rgseg]
        xor     si, si
        mov     bx, [ba_xptr]
        cmp     cx, [ba_xorleft]
        jbe     .cnt
        mov     cx, [ba_xorleft]
.cnt:   sub     [ba_xorleft], cx
        jcxz    .fin
.go:    mov     al, [bx]
        xor     [es:si], al
        inc     si
        inc     bx
        cmp     bx, ba_wmkey+10
        jb      .nw
        mov     bx, ba_wmkey
.nw:    loop    .go
.fin:   mov     [ba_xptr], bx
        pop     es
        pop     si
        pop     cx
        pop     bx
        pop     ax
.no:    ret

; ================= BAFH (S2 Huffman) decoder =================
; bitstream is MSB-first; byte source via [hbvec] (al = next byte,
; preserves bx,cx,dx,si,di,bp)

ba_hgetbit:                                ; CF = next bit; preserves ax,bx,cx,dx,si
        dec     byte [ba_hbleft]
        jns     .have
        push    ax
        call    word [ba_hbvec]
        mov     [ba_hbcur], al
        pop     ax
        mov     byte [ba_hbleft], 7
.have:  shl     byte [ba_hbcur], 1
        ret

; canonical decode: SI -> table {first[16]dw, limit[16]dw, base[16]dw, arrptr dw}
ba_hdec:                                   ; -> ax = symbol; clobbers bx,cx
        xor     ax, ax
        xor     cx, cx
.nb:    call    ba_hgetbit
        rcl     ax, 1
        inc     cx
        mov     bx, cx
        shl     bx, 1
        cmp     ax, [si+bx+32]          ; limit[len] = first+count
        jae     .nb
        sub     ax, [si+bx]             ; - first[len]
        add     ax, [si+bx+64]          ; + base[len]
        mov     bx, ax
        shl     bx, 1
        add     bx, [si+96]             ; symbol array
        mov     ax, [bx]
        ret

ba_hoff:                                   ; -> bx = match offset; clobbers ax,cx,dx,si
        mov     si, ba_hofftbl
        call    ba_hdec                    ; ax = bucket
        mov     bx, ax
        mov     cl, [ba_obits_t+bx]
        xor     ch, ch
        shl     bx, 1
        mov     dx, [ba_obase_t+bx]
        xor     bx, bx
        jcxz    .no
.eb:    call    ba_hgetbit
        rcl     bx, 1
        loop    .eb
.no:    add     bx, dx
        ret

ba_hbv_file:                               ; load phase: next file byte -> al
        push    si
        mov     si, [ba_hcur]
        cmp     si, [ba_iofill]
        jb      .ok
        call    ba_refill_io               ; si = iobuf, [iofill] updated
.ok:    lodsb
        mov     [ba_hcur], si
        pop     si
        ret

ba_hbv_xms:                                ; -s play: next packed byte from XMS -> al
        push    bx
        mov     bx, [ba_ppos]
        cmp     bx, [ba_pfill]
        jb      .ok
        call    ba_refill_p                ; sets [ppos]=iobuf
        mov     bx, [ba_ppos]
.ok:    mov     al, [bx]
        inc     bx
        mov     [ba_ppos], bx
        pop     bx
        ret

; build canonical tables from 274B of nibble code lengths in iobuf
ba_hlens   equ     ba_window                  ; scratch overlays (pre-load only)
ba_hcount  equ     ba_window+560
ba_hbuild:
        mov     word [ba_hsymtbl+96], ba_hsymarr
        mov     word [ba_hofftbl+96], ba_hoffarr
        mov     si, ba_iobuf               ; unpack 546 nibbles
        mov     di, ba_hlens
        mov     cx, 273
        push    es
        push    ds
        pop     es
.nb:    lodsb
        mov     ah, al
        and     al, 0Fh
        stosb
        mov     al, ah
        shr     al, 4
        stosb
        loop    .nb
        pop     es
        mov     bx, ba_hsymtbl
        mov     si, ba_hlens
        mov     cx, 519
        call    .one
        mov     bx, ba_hofftbl
        mov     si, ba_hlens+519
        mov     cx, 26
        ; fall through
.one:   push    si
        push    cx
        push    es
        push    ds
        pop     es
        mov     di, ba_hcount              ; zero counts
        xor     ax, ax
        mov     cx, 16
        rep stosw
        pop     es
        pop     cx
        pop     si
        push    si
        push    cx
.cnt:   lodsb                           ; count[len]++
        xor     ah, ah
        mov     di, ax
        shl     di, 1
        inc     word [ba_hcount+di]
        loop    .cnt
        xor     ax, ax                  ; first/limit/base for len 1..15
        xor     dx, dx
        mov     di, 2
.fl:    mov     [bx+di], ax             ; first[l]
        mov     cx, [ba_hcount+di]
        mov     [bx+di+64], dx          ; base[l]
        add     dx, cx
        add     ax, cx
        mov     [bx+di+32], ax          ; limit[l]
        shl     ax, 1
        add     di, 2
        cmp     di, 32
        jb      .fl
        mov     di, 2                   ; hcount <- running fill index = base
.ri:    mov     ax, [bx+di+64]
        mov     [ba_hcount+di], ax
        add     di, 2
        cmp     di, 32
        jb      .ri
        pop     cx
        pop     si
        mov     dx, [bx+96]             ; symbol array ptr
        push    bp
        xor     bp, bp                  ; symbol index
.fs:    lodsb
        or      al, al
        jz      .skip
        xor     ah, ah
        mov     di, ax
        shl     di, 1
        push    bx
        mov     bx, [ba_hcount+di]
        inc     word [ba_hcount+di]
        shl     bx, 1
        add     bx, dx
        mov     [bx], bp
        pop     bx
.skip:  inc     bp
        loop    .fs
        pop     bp
        ret

; ---- mem-save BAFH: decode until >=8192 parseable (mirror of ensure_s) ----
ba_ensure_h:
        push    ax
        push    bx
        push    cx
        push    dx
        push    si
        push    di
        push    es
        push    ds
        pop     es
        mov     di, [ba_wdec]
.loop:  mov     ax, [ba_rleft]
        or      ax, [ba_rleft+2]
        jz      .fin
        mov     ax, di
        sub     ax, [ba_winpos]
        cmp     ax, ba_AHEAD
        jae     .fin
        cmp     di, ba_window + ba_WINSZ - 272
        jb      .tok
        mov     bx, di                  ; slide: keep 8191 B of history
        sub     bx, 8191
        cmp     bx, [ba_winpos]
        jbe     .ks
        mov     bx, [ba_winpos]
.ks:    mov     si, bx
        mov     cx, di
        sub     cx, bx
        push    di
        mov     di, ba_window
        rep movsb
        pop     di
        sub     bx, ba_window
        sub     di, bx
        sub     [ba_winpos], bx
.tok:   mov     si, ba_hsymtbl
        call    ba_hdec
        cmp     ax, 256
        jae     .mat
        stosb
        sub     word [ba_rleft], 1
        sbb     word [ba_rleft+2], 0
        jmp     .loop
.mat:   sub     ax, 253
        push    ax
        call    ba_hoff
        pop     cx
        mov     si, di
        sub     si, bx
        sub     [ba_rleft], cx
        sbb     word [ba_rleft+2], 0
        rep movsb
        jmp     .loop
.fin:   mov     [ba_wdec], di
        mov     [ba_winfill], di
        pop     es
        pop     di
        pop     si
        pop     dx
        pop     cx
        pop     bx
        pop     ax
        ret

; ---- default mode: ensure >=8192 raw bytes parseable in play window ----
ba_ensure: mov     ax, [ba_winfill]
        sub     ax, [ba_winpos]
        cmp     ax, ba_AHEAD
        jae     .ok
        push    si
        push    di
        push    cx
        push    es
        push    ds
        pop     es
        mov     si, [ba_winpos]            ; slide rest to front
        mov     di, ba_window
        mov     cx, ax
        rep movsb
        mov     word [ba_winpos], ba_window
        add     ax, ba_window
        mov     [ba_winfill], ax
        ; pull from XMS: min(space, rleft) even
        mov     cx, ba_window + ba_WINSZ
        sub     cx, ax
        and     cx, 0FFFEh
        mov     bx, [ba_rleft+2]
        or      bx, bx
        jnz     .pull                   ; plenty left
        cmp     cx, [ba_rleft]
        jbe     .pull
        mov     cx, [ba_rleft]
        inc     cx
        and     cx, 0FFFEh
.pull:  jcxz    .done
        mov     [ba_emb_len], cx
        mov     word [ba_emb_len+2], 0
        mov     ax, [ba_xmshandle]
        mov     [ba_emb_srch], ax
        mov     ax, [ba_xoff]
        mov     [ba_emb_srco], ax
        mov     ax, [ba_xoff+2]
        mov     [ba_emb_srco+2], ax
        mov     word [ba_emb_dsth], 0
        mov     ax, [ba_winfill]
        mov     [ba_emb_dsto], ax
        mov     [ba_emb_dsto+2], cs
        mov     si, ba_emb
        mov     ah, 0Bh
        call    far [ba_xmsentry]
        add     [ba_xoff], cx
        adc     word [ba_xoff+2], 0
        add     [ba_winfill], cx
        sub     [ba_rleft], cx
        sbb     word [ba_rleft+2], 0
        jnc     .done
        xor     ax, ax
        mov     [ba_rleft], ax
        mov     [ba_rleft+2], ax
.done:  pop     es
        pop     cx
        pop     di
        pop     si
.ok:    ret

; ================= PWM audio track (-a FILE.SPK) =================
; SPKA: 'SPKA' u16 rate, u8 bits(4=IMA nibbles, 2=2-bit codes), u8 rsv,
;       u32 nsamples, s16 pred0, u8 index0, u8 pad, then the continuous
;       code stream (2-bit: 4 codes/byte LSB-first, bit1=sign bit0=mag).
; PIT ch2 mode-0 one-shot = PWM DAC; IRQ0 at rate*K (K: carrier >=13kHz);
; frame tick derived in the same ISR every frmirq IRQs -> A/V share one
; clock. Ring = 64KB segment at CS+1000h, staging at CS+2000h; the frame
; loop decodes <=2048 samples per call (audsvc), ISR only consumes.

ba_audinit:
        mov     dx, ba_aname
        mov     ax, 3D00h
        int     21h
        jc      .fail
        mov     [ba_afh], ax
        mov     bx, ax
        mov     cx, 16
        mov     dx, ba_iobuf
        mov     ah, 3Fh
        int     21h
        cmp     ax, 16
        jne     .fail2
        cmp     word [ba_iobuf], 0x5053
        jne     .fail2
        cmp     word [ba_iobuf+2], 0x414B
        jne     .fail2
        mov     al, [ba_iobuf+6]           ; 4 = IMA nibbles, 2 = 2-bit codes
        mov     [ba_abits], al
        cmp     al, 4
        je      .bok
        cmp     al, 2
        jne     .fail2
        mov     byte [ba_amode], 0         ; 2-bit: full rate only (no -h/-t)
.bok:   mov     ax, [ba_iobuf+12]
        mov     [ba_pred], ax
        mov     al, [ba_iobuf+14]
        mov     [ba_aidx], al
        mov     ax, [ba_iobuf+8]           ; nsamples -> input bytes = /2
        mov     dx, [ba_iobuf+10]
        shr     dx, 1
        rcr     ax, 1
        cmp     byte [ba_abits], 2         ; ... or /4 at 2-bit
        jne     .bw
        shr     dx, 1
        rcr     ax, 1
.bw:    mov     [ba_adleft], ax
        mov     [ba_adleft+2], dx
        mov     ax, [ba_iobuf+4]           ; sample rate
        cmp     ax, 1000
        jb      .fail2
        cmp     ax, 22050
        ja      .fail2
        cmp     byte [ba_amode], 0         ; -h/-t: decimated playback rate
        je      .radj
        cmp     byte [ba_amode], 2
        je      .r23
        shr     ax, 1                   ; -h: effective = rate/2
        jmp     .rchk
.r23:   add     ax, ax                  ; -t: effective = rate*2/3
        xor     dx, dx
        mov     bx, 3
        div     bx
.rchk:  cmp     ax, 1000
        jb      .fail2
.radj:  mov     bx, ax                  ; K: smallest with rate*K >= 13000
        mov     cl, 1
ba_PWMFLOOR equ 13000
.kl:    cmp     bx, ba_PWMFLOOR
        jae     .kd
        add     bx, ax
        inc     cl
        jmp     .kl
.kd:    mov     [ba_arep], cl
        mov     byte [ba_aprev], 80h       ; FOH interpolator state
        mov     dl, cl                  ; ring need = 512 samples * K + 68
        xor     dh, dh
        push    cx
        mov     cl, 9
        shl     dx, cl
        pop     cx
        add     dx, 68
        cmp     dx, 2116                ; .sil writes 2048: keep covered
        jae     .ane
        mov     dx, 2116
.ane:   mov     [ba_aneed], dx
        mov     si, bx                  ; apit = round(1193182/(rate*K))
        shr     si, 1
        mov     dx, 12h
        mov     ax, 34DEh
        add     ax, si
        adc     dx, 0
        div     bx
        mov     [ba_apit], ax
        mov     ax, bx                  ; frmirq = round(rate*K / fps)
        xor     dx, dx
        mov     cx, [ba_hdr+6]
        mov     si, cx
        shr     si, 1
        add     ax, si
        adc     dx, 0
        div     cx
        mov     [ba_frmirq], ax
        mov     bx, [ba_apit]              ; PWM xlat: i -> 1 + i*(D-2)/255
        sub     bx, 2
        xor     si, si
        mov     di, ba_xlattab
.tl:    mov     ax, si
        mul     bx
        mov     cx, 255
        div     cx
        inc     ax
        mov     [di], al
        inc     di
        inc     si
        cmp     si, 256
        jb      .tl
        mov     al, [ba_xlattab+128]
        mov     [ba_curpwm], al
        mov     [ba_asil], al
        mov     ax, [ba_audbase]        ; ring + staging segments (DMPLAY: behind the font-record buffers, not on top of them)
        mov     [ba_bufseg], ax
        add     ax, 1000h
        mov     [ba_stgseg], ax
        add     ax, 400h
        cmp     ax, [0002h]             ; PSP top of memory
        ja      .fail2
        push    es                      ; silence-fill the ring
        mov     es, [ba_bufseg]
        xor     di, di
        mov     al, [ba_asil]
        mov     cx, 8000h
        rep stosb
        mov     cx, 8000h
        rep stosb
        pop     es
        xor     ax, ax
        mov     [ba_playpos], ax
        mov     [ba_fillpos], ax
        ret
.fail2:
        mov     bx, [ba_afh]
        mov     ah, 3Eh
        int     21h
.fail:  mov     byte [ba_aflag], 0         ; fall back to silent video
        ret

; ---- copy the whole audio file into its own XMS block (load time) ----
; Playback then never touches the drive; falls back to file streaming
; if the extra alloc fails. Closes the audio file on success.
ba_audload:
        mov     ax, [ba_adleft]            ; KB = (bytes+1023)/1024 + 1
        mov     dx, [ba_adleft+2]
        add     ax, 1023
        adc     dx, 0
        mov     cx, 10
.dv:    shr     dx, 1
        rcr     ax, 1
        loop    .dv
        inc     ax
        mov     dx, ax
        mov     ah, 09h
        call    far [ba_xmsentry]
        or      ax, ax
        jz      .nox                    ; no room: keep streaming from file
        mov     [ba_ah2], dx
        xor     ax, ax
        mov     [ba_aoff], ax
        mov     [ba_aoff+2], ax
.cp:    mov     bx, [ba_afh]
        mov     cx, ba_IOSZ
        mov     dx, ba_iobuf
        mov     ah, 3Fh
        int     21h
        jc      .cpd
        or      ax, ax
        jz      .cpd
        mov     cx, ax
        inc     cx
        and     cx, 0FFFEh
        mov     [ba_emb_len], cx
        mov     word [ba_emb_len+2], 0
        mov     word [ba_emb_srch], 0
        mov     word [ba_emb_srco], ba_iobuf
        mov     [ba_emb_srco+2], cs
        mov     ax, [ba_ah2]
        mov     [ba_emb_dsth], ax
        mov     ax, [ba_aoff]
        mov     [ba_emb_dsto], ax
        mov     ax, [ba_aoff+2]
        mov     [ba_emb_dsto+2], ax
        push    si
        mov     si, ba_emb
        mov     ah, 0Bh
        call    far [ba_xmsentry]
        pop     si
        add     [ba_aoff], cx
        adc     word [ba_aoff+2], 0
        jmp     .cp
.cpd:   mov     bx, [ba_afh]               ; close the audio file
        mov     ah, 3Eh
        int     21h
        xor     ax, ax                  ; rewind for playback
        mov     [ba_aoff], ax
        mov     [ba_aoff+2], ax
        mov     byte [ba_a2x], 1
.nox:   ret

; ---- decode one <=1024-byte input slice into the ring (foreground) ----
ba_audsvc:
        cmp     byte [ba_aflag], 0
        je      .rtx
        cmp     byte [ba_apaused], 0
        jne     .rtx
        push    ax
        push    bx
        push    cx
        push    dx
        push    si
        push    di
        push    es
        mov     ax, [ba_playpos]           ; free-1 bytes (mod 64K)
        sub     ax, [ba_fillpos]
        dec     ax
        cmp     ax, [ba_aneed]             ; slice output = 2040 samples * K
        jb      .done
        mov     cx, 252                 ; slice: /2 and /3 both divide it;
        cmp     byte [ba_abits], 2         ; small so the K-fold FOH expansion
        jne     .slc                    ; never bursts past a frame budget
        mov     cx, 126                 ; 2-bit: 4 samp/byte (504 samples)
.slc:   cmp     word [ba_adleft+2], 0
        jne     .rd
        cmp     cx, [ba_adleft]
        jbe     .rd
        mov     cx, [ba_adleft]
        jcxz    .sil0
        jmp     .rd
.sil0:  jmp     .sil
.rd:
        cmp     byte [ba_a2x], 0
        je      .rdf
        mov     ax, cx                  ; cx already clamped to adleft
        inc     ax
        and     ax, 0FFFEh              ; even transfer length (slack-safe)
        mov     [ba_emb_len], ax
        mov     word [ba_emb_len+2], 0
        mov     ax, [ba_ah2]
        mov     [ba_emb_srch], ax
        mov     ax, [ba_aoff]
        mov     [ba_emb_srco], ax
        mov     ax, [ba_aoff+2]
        mov     [ba_emb_srco+2], ax
        mov     word [ba_emb_dsth], 0
        mov     word [ba_emb_dsto], 0
        mov     ax, [ba_stgseg]
        mov     [ba_emb_dsto+2], ax
        push    si
        mov     si, ba_emb
        mov     ah, 0Bh
        call    far [ba_xmsentry]
        pop     si
        mov     ax, cx                  ; cx bytes now at stageseg:0
        add     [ba_aoff], ax
        adc     word [ba_aoff+2], 0
        jmp     .rdok
.rdf:   mov     bx, [ba_afh]
        xor     dx, dx
        mov     ah, 3Fh
        push    ds
        mov     ds, [ba_stgseg]
        int     21h
        pop     ds
        jc      .sil0
.rdok:  mov     cx, ax
        jcxz    .sil0
        sub     [ba_adleft], cx
        sbb     word [ba_adleft+2], 0
        mov     es, [ba_bufseg]
        mov     di, [ba_fillpos]
        xor     si, si
        mov     ax, [ba_stgseg]
        push    ds
        mov     ds, ax
        cmp     byte [cs:ba_abits], 2
        je      .dl0b
        cmp     byte [cs:ba_amode], 1
        je      .m1
        ja      .m2
.dl0:   lodsb                           ; full rate: 2 samples/byte
        mov     ah, al
        and     al, 0Fh
        call    ba_ima1cs
        call    ba_putsmp
        mov     al, ah
        shr     al, 4
        call    ba_ima1cs
        call    ba_putsmp
        loop    .dl0
        jmp     .dend
.dl0b:  lodsb                           ; 2-bit: 4 samples/byte, LSB first
        mov     ah, al
        and     al, 3
        call    ba_ima2cs
        call    ba_putsmp
        mov     al, ah
        shr     al, 2
        and     al, 3
        call    ba_ima2cs
        call    ba_putsmp
        mov     al, ah
        shr     al, 4
        and     al, 3
        call    ba_ima2cs
        call    ba_putsmp
        mov     al, ah
        shr     al, 6
        call    ba_ima2cs
        call    ba_putsmp
        loop    .dl0b
        jmp     .dend
.m1:                                    ; -h: average pairs, 1 sample/byte
.dl1:   lodsb
        mov     ah, al
        and     al, 0Fh
        call    ba_ima1cs
        mov     [cs:ba_ttmp], al
        mov     al, ah
        shr     al, 4
        call    ba_ima1cs
        mov     bl, al
        mov     al, [cs:ba_ttmp]
        add     al, bl
        rcr     al, 1
        call    ba_putsmp
        loop    .dl1
        jmp     .dend
.m2:    mov     ax, cx                  ; -t: 3 bytes -> 4 samples
        xor     dx, dx
        mov     bx, 3
        div     bx
        mov     cx, ax
        jcxz    .dend                   ; (EOF tail <3 bytes dropped)
.dl2:   lodsb
        mov     ah, al
        and     al, 0Fh
        call    ba_ima1cs                  ; s1 -> out
        call    ba_putsmp
        mov     al, ah
        shr     al, 4
        call    ba_ima1cs                  ; s2
        mov     [cs:ba_ttmp], al
        lodsb
        mov     ah, al
        and     al, 0Fh
        call    ba_ima1cs                  ; s3
        mov     bl, al
        mov     al, [cs:ba_ttmp]
        add     al, bl
        rcr     al, 1                   ; avg(s2,s3) -> out
        call    ba_putsmp
        mov     al, ah
        shr     al, 4
        call    ba_ima1cs                  ; s4 -> out
        call    ba_putsmp
        lodsb
        mov     ah, al
        and     al, 0Fh
        call    ba_ima1cs                  ; s5
        mov     [cs:ba_ttmp], al
        mov     al, ah
        shr     al, 4
        call    ba_ima1cs                  ; s6
        mov     bl, al
        mov     al, [cs:ba_ttmp]
        add     al, bl
        rcr     al, 1                   ; avg(s5,s6) -> out
        call    ba_putsmp
        loop    .dl2
.dend:  pop     ds
        mov     [ba_fillpos], di
        jmp     .done
.sil:   mov     es, [ba_bufseg]            ; input exhausted: slice of silence
        mov     di, [ba_fillpos]
        mov     al, [ba_asil]
        mov     cx, 2048
        rep stosb
        mov     [ba_fillpos], di
.done:  pop     es
        pop     di
        pop     si
        pop     dx
        pop     cx
        pop     bx
        pop     ax
.rtx:   ret

; ---- IMA ADPCM step + PWM xlat: AL nibble -> AL PWM count ----
; DS may be the staging segment: all state via CS. Clobbers BX,DX.
ba_ima1cs:
        mov     bl, [cs:ba_aidx]
        xor     bh, bh
        shl     bx, 1
        mov     dx, [cs:ba_steptab+bx]
        mov     bx, dx
        shr     bx, 3                   ; diff = step>>3
        test    al, 4
        jz      .t2
        add     bx, dx
.t2:    shr     dx, 1
        test    al, 2
        jz      .t1
        add     bx, dx
.t1:    shr     dx, 1
        test    al, 1
        jz      .t0
        add     bx, dx
.t0:    mov     dx, [cs:ba_pred]
        or      bx, bx
        js      .sat
        test    al, 8
        jnz     .neg
        add     dx, bx
        jno     .st
        mov     dx, 7FFFh
        jmp     .st
.neg:   sub     dx, bx
        jno     .st
        mov     dx, 8000h
        jmp     .st
.sat:   mov     dx, 7FFFh
        test    al, 8
        jz      .st
        mov     dx, 8000h
.st:    mov     [cs:ba_pred], dx
        mov     bl, al
        and     bx, 7
        mov     bl, [cs:ba_idxtab+bx]
        mov     al, [cs:ba_aidx]
        add     al, bl
        jns     .c1
        xor     al, al
.c1:    cmp     al, 88
        jbe     .c2
        mov     al, 88
.c2:    mov     [cs:ba_aidx], al
        mov     al, dh                  ; raw u8 sample (PWMX xlats later)
        add     al, 80h
        ret

; ---- 2-bit ADPCM step: AL code (bit1=sign, bit0=mag) -> AL raw u8 ----
; diff = step/2 + mag*step; index += mag ? +2 : -1. Clobbers BX,DX.
ba_ima2cs:
        mov     bl, [cs:ba_aidx]
        xor     bh, bh
        shl     bx, 1
        mov     dx, [cs:ba_steptab+bx]
        mov     bx, dx
        shr     bx, 1                   ; diff = step>>1
        test    al, 1
        jz      .t0
        add     bx, dx                  ; + step (mag bit)
.t0:    mov     dx, [cs:ba_pred]
        or      bx, bx
        js      .sat                    ; diff >= 8000h -> rail
        test    al, 2
        jnz     .neg
        add     dx, bx
        jno     .st
        mov     dx, 7FFFh
        jmp     .st
.neg:   sub     dx, bx
        jno     .st
        mov     dx, 8000h
        jmp     .st
.sat:   mov     dx, 7FFFh
        test    al, 2
        jz      .st
        mov     dx, 8000h
.st:    mov     [cs:ba_pred], dx
        mov     bl, al
        and     bx, 1
        mov     bl, [cs:ba_idx2tab+bx]
        mov     al, [cs:ba_aidx]
        add     al, bl
        jns     .c1
        xor     al, al
.c1:    cmp     al, 88
        jbe     .c2
        mov     al, 88
.c2:    mov     [cs:ba_aidx], al
        mov     al, dh
        add     al, 80h
        ret

; ---- FOH emit: AL = raw u8 sample -> K linear-interp PWM bytes at ES:DI
; (kills the ZOH image "whistle": first-order hold = sinc^2 rolloff).
; Preserves AX,CX,SI; clobbers BX,DX; advances DI by K (ring wraps).
ba_putsmp:
        push    cx
        push    ax
        mov     cl, [cs:ba_arep]
        xor     ch, ch
        mov     bl, [cs:ba_aprev]
        mov     [cs:ba_aprev], al
        xor     bh, bh                  ; bx = prev
        xor     ah, ah                  ; ax = cur
        sub     ax, bx                  ; diff (signed, -255..255)
        xchg    bx, ax                  ; bx = diff, ax = prev
        mov     dh, al
        xor     dl, dl                  ; dx = prev<<8 = acc
        push    dx
        mov     ax, 256
        imul    bx                      ; dx:ax = diff<<8
        idiv    cx                      ; ax = step per carrier tick
        pop     bx                      ; bx = acc
.ps:    add     bx, ax
        push    ax
        mov     al, bh                  ; acc>>8 = interpolated u8
        push    bx
        mov     bl, al
        xor     bh, bh
        mov     al, [cs:ba_xlattab+bx]
        pop     bx
        stosb
        pop     ax
        loop    .ps
        pop     ax
        pop     cx
        ret

; ---- IRQ0 in audio mode: PWM DAC + sample advance + frame tick ----
ba_int8a:
        push    ax
        mov     al, [cs:ba_curpwm]
        out     42h, al                 ; restart ch2 one-shot = DAC
        cmp     byte [cs:ba_apaused], 0
        jne     .acc                    ; paused: freeze sample+frame clock
        push    si                      ; ring is carrier-rate (FOH):
        push    ds                      ; consume one byte EVERY IRQ
        mov     si, [cs:ba_playpos]
        mov     ds, [cs:ba_bufseg]
        lodsb
        pop     ds
        mov     [cs:ba_playpos], si
        cmp     byte [cs:ba_amuted], 0
        jne     .nm
        mov     [cs:ba_curpwm], al
.nm:    pop     si
        dec     word [cs:ba_fcnt]
        jnz     .acc
        mov     ax, [cs:ba_frmirq]
        mov     [cs:ba_fcnt], ax
        inc     word [cs:ba_tick]
.acc:
        mov     ax, [cs:ba_apit]
        add     [cs:ba_accum], ax
        jc      .chain                  ; 65536 PIT ticks -> BIOS 18.2 Hz
        mov     al, 20h
        out     20h, al
        pop     ax
        iret
.chain: pop     ax
        jmp     far [cs:ba_oldvec]

; ---- mode 3 + blink off + cursor off + 8-dot ----
ba_vidinit:
        mov     ax, 0003h
        int     10h
        mov     ax, 1003h
        xor     bl, bl
        int     10h
        mov     ah, 01h
        mov     cx, 2000h
        int     10h
        mov     dx, 3CCh                ; 25 MHz dot clock
        in      al, dx
        and     al, 0F3h
        mov     dx, 3C2h
        out     dx, al
        mov     dx, 3C4h                ; 8-dot chars
        mov     al, 01h
        out     dx, al
        inc     dx
        in      al, dx
        or      al, 01h
        out     dx, al
        mov     dx, 3DAh                ; pel panning 0
        in      al, dx
        mov     dx, 3C0h
        mov     al, 33h
        out     dx, al
        xor     al, al
        out     dx, al
        mov     si, ba_dac12               ; 12-level red ramp into free DAC regs
        mov     cx, 12
.dac:   lodsb
        mov     dx, 3C8h
        out     dx, al
        inc     dx
        lodsb
        out     dx, al
        lodsb
        out     dx, al
        lodsb
        out     dx, al
        loop    .dac
        ret

; ---- upload 10 kanji half-glyphs to chars 80h-89h ----
ba_kanjiup:
        push    es
        mov     dx, 3C4h
        mov     ax, 0402h
        out     dx, ax
        mov     ax, 0604h
        out     dx, ax
        mov     dx, 3CEh
        mov     ax, 0204h
        out     dx, ax
        mov     ax, 0005h
        out     dx, ax
        mov     ax, 0406h
        out     dx, ax
        mov     ax, 0A000h
        mov     es, ax
        mov     di, 80h*32
        mov     si, ba_kanjifont
        cmp     byte [ba_qflag], 0
        je      .ksel
        mov     si, ba_kanjifont2          ; -q: the other blessing
.ksel:
        mov     cx, 30
.g:     movsw
        movsw
        movsw
        movsw
        movsw
        movsw
        movsw
        movsw
        add     di, 16
        loop    .g
        mov     dx, 3C4h
        mov     ax, 0302h
        out     dx, ax
        mov     ax, 0204h
        out     dx, ax
        mov     dx, 3CEh
        mov     ax, 0004h
        out     dx, ax
        mov     ax, 1005h
        out     dx, ax
        mov     ax, 0E06h
        out     dx, ax
        pop     es
        ret

; ---- draw the two loading lines (lower right) ----
ba_drawload:
        push    es
        mov     ax, 0B800h
        mov     es, ax
        mov     di, (18*80+49)*2        ; kanji top row (15 cells)
        mov     al, 80h
        mov     ah, 08h                 ; dark gray (unlit)
        mov     cx, 15
.k1:    stosw
        inc     al
        loop    .k1
        mov     di, (19*80+49)*2        ; kanji bottom row
        mov     al, 8Fh
        mov     cx, 15
.k2:    stosw
        inc     al
        loop    .k2
        mov     di, (20*80+56)*2        ; NowLoading... row
        mov     si, ba_nltext
        mov     ah, 01h                 ; ramp bright (breathing)
        mov     cx, 13
.n:     lodsb
        stosw
        loop    .n
        mov     di, (24*80)*2           ; hidden watermark
        mov     si, ba_wmkey
        xor     ah, ah
        mov     cx, 10
.w:     lodsb
        stosw
        loop    .w
        pop     es
        ret

; ---- light letters as xoff passes thresholds ----
ba_progress:
        push    ax
        push    bx
        push    cx
        push    es
        mov     ah, 01h                 ; SPACE toggles gray bg (easter egg)
        int     16h
        jz      .nokey
        mov     ah, 00h
        int     16h
        cmp     al, ' '
        jne     .nokey
        xor     byte [ba_bgbase], 70h
        mov     ax, 0B800h
        mov     es, ax
        mov     bx, 1
        mov     cx, 2000
.rebg:  mov     al, [es:bx]
        and     al, 0Fh
        or      al, [ba_bgbase]
        mov     [es:bx], al
        inc     bx
        inc     bx
        loop    .rebg
.nokey: mov     ax, 0040h               ; breathing NowLoading (12 reds, 32 phases)
        mov     es, ax
        mov     ax, [es:006Ch]
        and     al, 31
        cmp     al, [ba_lastph]
        je      .nblk
        mov     [ba_lastph], al
        mov     bl, al
        xor     bh, bh
        mov     ah, [ba_breath32+bx]
        or      ah, [ba_bgbase]
.ph:    mov     bx, (20*80+56)*2+1
        push    ax
        mov     ax, 0B800h
        mov     es, ax
        pop     ax
        mov     cx, 13
.bl:    mov     [es:bx], ah
        inc     bx
        inc     bx
        loop    .bl
.nblk:  pop     es
        pop     cx
        pop     bx
        pop     ax
        push    ax
.chk:   cmp     byte [ba_curlet], 15
        jae     .done
        mov     ax, [ba_xoff+2]
        cmp     ax, [ba_lnext+2]
        jb      .done
        ja      .go
        mov     ax, [ba_xoff]
        cmp     ax, [ba_lnext]
        jb      .done
.go:    call    ba_lightone
        jmp     .chk
.done:  pop     ax
        ret

ba_lightone:
        push    ax
        push    bx
        push    es
        mov     bl, [ba_curlet]            ; one 8px column strip, both rows
        xor     bh, bh
        shl     bx, 1
        mov     ax, 0B800h
        mov     es, ax
        push    bx
        add     bx, (18*80+49)*2+1
        mov     al, 0Fh                 ; bright white (+bg)
        or      al, [ba_bgbase]
        mov     [es:bx], al
        pop     bx
        add     bx, (19*80+49)*2+1
        mov     [es:bx], al
        inc     byte [ba_curlet]
        mov     ax, [ba_lstep]
        add     [ba_lnext], ax
        mov     ax, [ba_lstep+2]
        adc     [ba_lnext+2], ax
        pop     es
        pop     bx
        pop     ax
        ret

; ---- apply prev+cur font buffers to inactive bank ----
ba_applyfonts:
        push    es
        push    si
        push    di
        push    cx
        push    dx
        push    bx
        mov     dx, 3C4h
        mov     ax, 0402h
        out     dx, ax
        mov     ax, 0604h
        out     dx, ax
        mov     dx, 3CEh
        mov     ax, 0204h
        out     dx, ax
        mov     ax, 0005h
        out     dx, ax
        mov     ax, 0406h
        out     dx, ax
        mov     ax, 0A000h
        mov     es, ax
        mov     al, [ba_bankinact]
        xor     ah, ah
        mov     cl, 13
        shl     ax, cl                  ; bank base 0/2000h
        push    ax
        mov     si, [ba_fpprev]
        mov     bx, ax
        push    word [ba_fpcur]
        push    ds
        mov     ds, [ba_fbseg]
        call    .one
        pop     ds
        pop     si                      ; cur-buffer offset
        pop     bx                      ; bank base (outer push)
        push    ds
        mov     ds, [ba_fbseg]
        call    .one
        pop     ds
        mov     dx, 3C4h
        mov     ax, 0302h
        out     dx, ax
        mov     ax, 0204h
        out     dx, ax
        mov     dx, 3CEh
        mov     ax, 0004h
        out     dx, ax
        mov     ax, 1005h
        out     dx, ax
        mov     ax, 0E06h
        out     dx, ax
        pop     bx
        pop     dx
        pop     cx
        pop     di
        pop     si
        pop     es
        ret
.one:   lodsw
        mov     cx, ax
        jcxz    .done
.g:     push    cx
        lodsb                           ; slot
        xor     ah, ah
        mov     di, ax
        mov     cl, 5
        shl     di, cl
        add     di, bx
        movsw
        movsw
        movsw
        movsw
        movsw
        movsw
        movsw
        movsw
        pop     cx
        loop    .g
.done:  ret

; ---- BAFP: apply prev+cur dual-bank buffers to the inactive map PAIR ----
ba_applyfp:
        push    es
        push    si
        push    di
        push    cx
        push    dx
        push    bx
        push    bp
        mov     dx, 3C4h
        mov     ax, 0402h
        out     dx, ax
        mov     ax, 0604h
        out     dx, ax
        mov     dx, 3CEh
        mov     ax, 0204h
        out     dx, ax
        mov     ax, 0005h
        out     dx, ax
        mov     ax, 0406h
        out     dx, ax
        mov     ax, 0A000h
        mov     es, ax
        mov     al, [ba_bankinact]
        xor     ah, ah
        mov     cl, 15
        shl     ax, cl                  ; pair base 0 / 8000h
        mov     bp, ax
        mov     si, [ba_fpprev]
        push    word [ba_fpcur]
        push    ds
        mov     ds, [ba_fbseg]
        call    .pair
        pop     ds
        pop     si
        push    ds
        mov     ds, [ba_fbseg]
        call    .pair
        pop     ds
        mov     dx, 3C4h
        mov     ax, 0302h
        out     dx, ax
        mov     ax, 0204h
        out     dx, ax
        mov     dx, 3CEh
        mov     ax, 0004h
        out     dx, ax
        mov     ax, 1005h
        out     dx, ax
        mov     ax, 0E06h
        out     dx, ax
        pop     bp
        pop     bx
        pop     dx
        pop     cx
        pop     di
        pop     si
        pop     es
        ret
.pair:  mov     bx, bp                  ; bank A = map 0/2
        call    .grp
        mov     bx, bp
        add     bx, 4000h               ; bank B = map 1/3, fall through
.grp:   lodsb                           ; group count
        mov     dl, al
        or      dl, dl
        jz      .gz
.gl:    lodsb                           ; slot low byte
        xor     ah, ah
        mov     di, ax
        shl     di, 5
        add     di, bx
        movsw
        movsw
        movsw
        movsw
        movsw
        movsw
        movsw
        movsw
        dec     dl
        jnz     .gl
.gz:    ret

; ---- helpers: clear text screen / mode-dispatching prefix pull ----
ba_clrscr: push    es
        mov     ax, 0B800h
        mov     es, ax
        xor     di, di
        mov     ax, 0F00h               ; char 0, both pages
        mov     cx, 1800h
        rep stosw
        pop     es
        ret
ba_prefxp: cmp     byte [ba_memsave], 0
        jne     .s
        jmp     ba_xmspull
.s:     jmp     ba_prefpull

; ---- font upload (plane 2) ----
ba_loadfont:
        push    es
        mov     dx, 3C4h
        mov     ax, 0402h
        out     dx, ax
        mov     ax, 0604h
        out     dx, ax
        mov     dx, 3CEh
        mov     ax, 0204h
        out     dx, ax
        mov     ax, 0005h
        out     dx, ax
        mov     ax, 0406h
        out     dx, ax
        mov     ax, 0A000h
        mov     es, ax
        mov     di, [ba_lfbase]
        mov     si, ba_fontbuf
        mov     cx, 256
.g:     movsw
        movsw
        movsw
        movsw
        movsw
        movsw
        movsw
        movsw
        add     di, 16
        loop    .g
        mov     dx, 3C4h
        mov     ax, 0302h
        out     dx, ax
        mov     ax, 0204h
        out     dx, ax
        mov     dx, 3CEh
        mov     ax, 0004h
        out     dx, ax
        mov     ax, 1005h
        out     dx, ax
        mov     ax, 0E06h
        out     dx, ax
        pop     es
        ret

; ---- frame-rate ISR with proper 18.2 Hz BIOS chaining ----
ba_int8h:
        inc     word [cs:ba_tick]
        push    ax
        mov     ax, [cs:ba_fpsdiv]
        add     [cs:ba_accum], ax
        pop     ax
        jc      .chain
        push    ax
        mov     al, 20h
        out     20h, al
        pop     ax
        iret
.chain: jmp     far [cs:ba_oldvec]


ba_datname db 'BADAPPLE.DAT', 0            ; default video (arg overrides)
        times 50 db 0
ba_msgxms  db 'not enough extended memory (XMS) for this movie - or no XMS driver (load HIMEM.SYS)', 13, 10, '$'
ba_needkb  dw 0
ba_xmsfree dw 0
ba_budget  dw 0
ba_audkb   dw 0
ba_mem_kb  dw 0                         ; -m KB (0 = all the memory there is), copied by the shell
ba_sopt    db 0                         ; -s: always stream the packed movie
ba_ringmode db 0
ba_memsave db 0                         ; the packed movie is decoded on the fly (set together with ba_ringmode)
ba_rg_eof  db 0
ba_rgseg   dw 0
ba_audbase dw 0
ba_rg_sz   dd 0
ba_rg_w    dd 0
ba_rg_r    dd 0
ba_rg_fleft dd 0
ba_rg_want dw 0
ba_rg_ch   dw ba_RGCH
ba_rg_hold db 0
ba_rg_got  dw 0
ba_rg_ax   dw 0
ba_rg_cf   db 0

ba_fh       dw 0
ba_iofill   dw 0
ba_xmsentry dd 0
ba_xmshandle dw 0
ba_xoff     dd 0
ba_rleft    dd 0
ba_winpos   dw 0
ba_winfill  dw 0
ba_frame    dw 0
ba_nframes  dw 0
ba_lastdiv  dw 0
ba_oldvec   dd 0
ba_tick     dw 0
ba_accum    dw 0
ba_emb:
ba_emb_len  dd 0
ba_emb_srch dw 0
ba_emb_srco dd 0
ba_emb_dsth dw 0
ba_emb_dsto dd 0
ba_lstep    dd 0
ba_lnext    dd 0
ba_curlet   db 0
ba_lastph   db 0FFh
ba_bgbase   db 0
ba_breath32 db 1,1,1,1,2,3,4,5,6,9,10,11,12,13,14,14,14,14,14,13,12,11,10,9,6,5,4,3,2,1,1,1
ba_dac12    db 1,63,32,32, 2,59,27,27, 3,54,23,23, 4,50,19,19, 5,45,16,16, 20,41,12,12, 57,36,9,9, 58,32,6,6, 59,27,4,4, 60,23,2,2, 61,18,1,1, 62,14,0,0
ba_backoff  dw 1000h
ba_muted    db 0
ba_qflag    db 0
ba_xorleft  dw 0
ba_xptr     dw ba_wmkey
ba_preflen  dw 0
ba_fpsdiv   dw 39773
ba_wdec     dw 0
ba_prleft   dd 0
ba_ppos     dw 0
ba_pfill    dw 0
ba_pflag    db 0
ba_attr4    db 07h, 0Fh, 70h, 78h          ; [inv*2+bank]
ba_bkptr    dw 0
ba_bkcur    db 0
ba_bkleft   db 0
ba_hbleft   db 0
ba_hbcur    db 0
ba_hcur     dw 0
ba_hbvec    dw ba_hbv_file
ba_aflag    db 1                           ; default audio on; open failure or
ba_amuted   db 0                           ; -n falls back to the DAT melody
ba_apaused  db 0
ba_ttmp     db 0
ba_aname    db 'BADAPPLE.SPK', 0           ; default track (-a overrides)
         times 50 db 0
ba_afh      dw 0
ba_apit     dw 0
ba_frmirq   dw 0
ba_fcnt     dw 0
ba_arep     db 1
ba_arepc    db 1
ba_aprev    db 80h                         ; FOH interpolator last sample
ba_aneed    dw 2100                        ; ring space for one slice (2048*K)
ba_pred     dw 0
ba_aidx     db 0
ba_curpwm   db 0
ba_asil     db 0
ba_adleft   dd 0
ba_bufseg   dw 0
ba_stgseg   dw 0
ba_playpos  dw 0
ba_fillpos  dw 0
ba_ah2      dw 0                           ; audio XMS handle (0 = file mode)
ba_aoff     dd 0
ba_a2x      db 0
ba_skipvs   db 0
ba_abits    db 4                           ; SPKA sample depth (4 or 2)
ba_idxtab   db -1, -1, -1, -1, 2, 4, 6, 8
ba_idx2tab  db -1, 2
ba_steptab: dw 7,8,9,10,11,12,13,14,16,17,19,21,23,25,28,31
         dw 34,37,41,45,50,55,60,66,73,80,88,97,107,118,130,143
         dw 157,173,190,209,230,253,279,307,337,371,408,449,494,544,598,658
         dw 724,796,876,963,1060,1166,1282,1411,1552,1707,1878,2066,2272,2499
         dw 2749,3024,3327,3660,4026,4428,4871,5358,5894,6484,7132,7845
         dw 8630,9493,10442,11487,12635,13899,15289,16818,18500,20350
         dw 22385,24623,27086,29794,32767
ba_obase_t  dw 1,2,3,4,5,7,9,13,17,25,33,49,65,97,129,193,257,385,513,769
         dw 1025,1537,2049,3073,4097,6145
ba_obits_t  db 0,0,0,0,1,1,2,2,3,3,4,4,5,5,6,6,7,7,8,8,9,9,10,10,11,11
ba_wmkey    db 'Swan@0x557'
ba_bankinact db 1
ba_sr3t     db 0, 30h          ; map 0 @0000h, map 4 @2000h (NOT 05h=map1@4000h!)
ba_lfbase   dw 0
ba_fpcur    dw 0                   ; offsets within [fbseg]
ba_fpprev   dw ba_FBSZ
ba_fbseg    dw 0
ba_nltext   db 'NowLoading...'
ba_kanjifont:
        db 000h,000h,000h,000h,000h,000h,000h,000h,000h,003h,007h,007h,007h,00Eh,00Eh,01Ch
        db 000h,000h,000h,000h,000h,000h,01Ch,01Ch,01Ch,09Ch,01Ch,01Ch,01Ch,01Ch,01Ch,01Ch
        db 000h,000h,000h,000h,000h,000h,000h,000h,000h,0E0h,070h,038h,038h,01Ch,01Ch,000h
        db 000h,000h,000h,000h,000h,000h,000h,000h,000h,03Fh,03Fh,000h,001h,001h,003h,003h
        db 000h,000h,000h,000h,000h,038h,038h,070h,070h,0FFh,0FFh,0E0h,0C0h,0C1h,0C1h,081h
        db 000h,000h,000h,000h,000h,000h,000h,000h,000h,0FEh,0FEh,0E0h,0E0h,0C0h,0C0h,0C0h
        db 000h,000h,000h,000h,000h,006h,00Eh,007h,03Fh,001h,001h,001h,003h,007h,007h,00Fh
        db 000h,000h,000h,000h,000h,000h,01Fh,01Fh,0FCh,0DCh,0DCh,0DCh,09Fh,09Fh,09Ch,0DCh
        db 000h,000h,000h,000h,000h,018h,0FCh,0F0h,000h,000h,000h,000h,0FEh,0FCh,0F0h,0F0h
        db 000h,000h,000h,000h,000h,000h,006h,007h,007h,03Fh,001h,001h,001h,003h,007h,007h
        db 000h,000h,000h,000h,000h,000h,003h,003h,03Fh,0FFh,0E3h,0DFh,0DFh,087h,087h,03Fh
        db 000h,000h,000h,000h,000h,000h,080h,080h,0FEh,0FCh,080h,0FCh,0FCh,000h,000h,0FEh
        db 000h,000h,000h,000h,000h,000h,000h,000h,00Fh,01Fh,01Ch,01Ch,01Ch,01Ch,01Ch,01Ch
        db 000h,000h,000h,000h,000h,01Ch,01Ch,01Ch,0FFh,0FFh,01Ch,01Ch,01Ch,01Ch,01Ch,01Ch
        db 000h,000h,000h,000h,000h,000h,000h,000h,0F8h,0FCh,01Ch,01Ch,01Ch,01Ch,01Ch,01Ch
        db 01Ch,000h,000h,000h,000h,000h,000h,007h,03Fh,01Eh,000h,000h,000h,000h,000h,000h
        db 01Ch,01Ch,01Dh,01Bh,00Fh,01Fh,0FCh,0F0h,0C0h,000h,000h,000h,000h,000h,000h,000h
        db 070h,0F0h,0E0h,0C0h,080h,000h,000h,000h,000h,000h,000h,000h,000h,000h,000h,000h
        db 007h,003h,000h,000h,000h,000h,003h,01Fh,00Eh,000h,000h,000h,000h,000h,000h,000h
        db 083h,0E7h,0FFh,03Fh,03Fh,07Bh,0F0h,0C0h,000h,000h,000h,000h,000h,000h,000h,000h
        db 080h,080h,000h,000h,080h,0E0h,0F8h,07Ch,018h,000h,000h,000h,000h,000h,000h,000h
        db 01Fh,03Fh,007h,007h,007h,007h,007h,007h,007h,000h,000h,000h,000h,000h,000h,000h
        db 0D8h,038h,038h,038h,070h,070h,0F0h,0E0h,000h,000h,000h,000h,000h,000h,000h,000h
        db 0F0h,0F0h,0F0h,0F0h,0F0h,0F0h,0F0h,0F0h,070h,000h,000h,000h,000h,000h,000h,000h
        db 00Fh,01Fh,03Fh,007h,007h,007h,007h,007h,007h,007h,000h,000h,000h,000h,000h,000h
        db 0CEh,0EEh,0EFh,07Fh,01Fh,03Bh,071h,0F0h,060h,000h,000h,000h,000h,000h,000h,000h
        db 038h,038h,0FEh,0FCh,038h,0B8h,0B8h,038h,0F8h,0F0h,000h,000h,000h,000h,000h,000h
        db 01Fh,01Fh,01Ch,000h,000h,000h,000h,000h,000h,000h,000h,000h,000h,000h,000h,000h
        db 0FFh,0FFh,01Ch,01Ch,01Ch,01Ch,01Ch,01Ch,01Ch,000h,000h,000h,000h,000h,000h,000h
        db 0FCh,0FCh,01Ch,000h,000h,000h,000h,000h,000h,000h,000h,000h,000h,000h,000h,000h
ba_kanjifont2:
        db 000h,000h,000h,000h,000h,000h,000h,000h,000h,003h,007h,007h,007h,00Eh,00Eh,01Ch
        db 000h,000h,000h,000h,000h,000h,01Ch,01Ch,01Ch,09Ch,01Ch,01Ch,01Ch,01Ch,01Ch,01Ch
        db 000h,000h,000h,000h,000h,000h,000h,000h,000h,0E0h,070h,038h,038h,01Ch,01Ch,000h
        db 000h,000h,000h,000h,000h,000h,000h,000h,000h,03Fh,03Fh,000h,001h,001h,003h,003h
        db 000h,000h,000h,000h,000h,038h,038h,070h,070h,0FFh,0FFh,0E0h,0C0h,0C1h,0C1h,081h
        db 000h,000h,000h,000h,000h,000h,000h,000h,000h,0FEh,0FEh,0E0h,0E0h,0C0h,0C0h,0C0h
        db 000h,000h,000h,000h,000h,000h,007h,007h,007h,007h,03Fh,01Fh,007h,007h,007h,007h
        db 000h,000h,000h,000h,000h,000h,000h,01Fh,01Fh,01Ch,0FCh,0DCh,01Ch,01Fh,01Fh,0FCh
        db 000h,000h,000h,000h,000h,000h,018h,0FCh,0F0h,000h,000h,000h,000h,0FEh,0FCh,0F0h
        db 000h,000h,000h,000h,000h,000h,000h,000h,01Fh,000h,000h,00Fh,00Fh,000h,03Fh,03Fh
        db 000h,000h,000h,000h,000h,000h,038h,038h,0FFh,078h,038h,0FFh,0FFh,070h,0FFh,0FFh
        db 000h,000h,000h,000h,000h,000h,000h,000h,0FCh,000h,000h,0F8h,0F8h,000h,0FCh,0FEh
        db 000h,000h,000h,000h,000h,000h,000h,000h,00Fh,01Fh,01Ch,01Ch,01Ch,01Ch,01Ch,01Ch
        db 000h,000h,000h,000h,000h,01Ch,01Ch,01Ch,0FFh,0FFh,01Ch,01Ch,01Ch,01Ch,01Ch,01Ch
        db 000h,000h,000h,000h,000h,000h,000h,000h,0F8h,0FCh,01Ch,01Ch,01Ch,01Ch,01Ch,01Ch
        db 01Ch,000h,000h,000h,000h,000h,000h,007h,03Fh,01Eh,000h,000h,000h,000h,000h,000h
        db 01Ch,01Ch,01Dh,01Bh,00Fh,01Fh,0FCh,0F0h,0C0h,000h,000h,000h,000h,000h,000h,000h
        db 070h,0F0h,0E0h,0C0h,080h,000h,000h,000h,000h,000h,000h,000h,000h,000h,000h,000h
        db 007h,003h,000h,000h,000h,000h,003h,01Fh,00Eh,000h,000h,000h,000h,000h,000h,000h
        db 083h,0E7h,0FFh,03Fh,03Fh,07Bh,0F0h,0C0h,000h,000h,000h,000h,000h,000h,000h,000h
        db 080h,080h,000h,000h,080h,0E0h,0F8h,07Ch,018h,000h,000h,000h,000h,000h,000h,000h
        db 007h,03Fh,03Fh,007h,007h,007h,007h,007h,03Fh,01Eh,000h,000h,000h,000h,000h,000h
        db 0FCh,098h,038h,038h,038h,070h,070h,0F0h,0E0h,000h,000h,000h,000h,000h,000h,000h
        db 0F0h,0F0h,0F0h,0F0h,0F0h,0F0h,0F0h,0F0h,0F0h,070h,000h,000h,000h,000h,000h,000h
        db 001h,001h,003h,007h,007h,00Eh,03Ch,018h,000h,000h,000h,000h,000h,000h,000h,000h
        db 0E0h,0C0h,0FFh,0FFh,060h,070h,078h,030h,007h,007h,000h,000h,000h,000h,000h,000h
        db 0E0h,0E0h,0FCh,0FCh,0E0h,0E0h,0E0h,0E0h,0E0h,0E0h,000h,000h,000h,000h,000h,000h
        db 01Fh,01Fh,01Ch,000h,000h,000h,000h,000h,000h,000h,000h,000h,000h,000h,000h,000h
        db 0FFh,0FFh,01Ch,01Ch,01Ch,01Ch,01Ch,01Ch,01Ch,000h,000h,000h,000h,000h,000h,000h
        db 0FCh,0FCh,01Ch,000h,000h,000h,000h,000h,000h,000h,000h,000h,000h,000h,000h,000h
ba_engine_end:

; ============================================================================ graphics engine (SMV / SMx / SMVC movies)
; The player of SMVPLAY (salute edition) - SMV1/SMV2 movies, 1x1 pixel updates, VGA mode 13h, optional SPKA PWM sound - as a module of DMPLAY.
; The movie and the sound are STREAMED through two ring buffers in EXTENDED memory (default budget: ALL the free extended memory, -m KB limits it): HIMEM.SYS (XMS)
; - or the built-in A20 / extended-memory finder - hands out one block, the program enters UNREAL MODE once (FS and GS get 4 GB segment limits and keep them in real
; mode) and reads the rings with mov al,[fs:esi]; it draws straight into the VGA window with mov [fs:edi],al.  Under EMM386 / QEMM (V86 mode, no unreal mode)
; the rings stay in XMS and are reached with XMS block moves.  Loading impact: playback starts after a prefill; after that the disk is read in small chunks only
; during idle time.  A movie that fits in the ring ends up fully resident (-l then never touches the disk).
; Movie format: see smv_enc.py.  Per frame: KEY (whole picture) or DIFF ([skip][count][bytes]...), raw / LZSS / LZHUFF.
RINGMASK        equ 32767
RINGHI          equ 24576
MAGICSMV        equ 0x31564D53          ; 'SMV1'
MAGICSMV2       equ 0x32564D53          ; 'SMV2' (SMV1 + a Huffman table)
MAGICSMX1       equ 0x31784D53          ; 'SMx1' = SMV1 with the movie file XORed with the key (salute edition)
MAGICSMX2       equ 0x32784D53          ; 'SMx2'
MAGICSMVC       equ 0x43564D53          ; 'SMVC' = a combined file: 24-byte header, the movie file, the sound file
MAGICSPK        equ 0x414B5053          ; 'SPKA'

; ============================================================================ entry (jumped to from the DMPLAY shell)
smv_start:
        cld
        mov     ax, cs
        mov     ds, ax
        mov     es, ax
        add     ax, 1000h
        mov     [segraw], ax                    ; 64K raw frame buffer (also the file loading buffer)
        add     ax, 1000h
        mov     [segring], ax                   ; 32K sound output ring
        add     ax, 800h
        mov     [segld], ax                     ; 32K disk read buffer
        call    parse_cmdline
        call    first_smv
        call    detect_type                     ; DMPLAY: an ASCII-anime movie? then the text-mode engine takes over and this never returns
        call    default_spk
        smsw    ax                              ; protected / V86 mode already (EMM386, QEMM, Windows)? then unreal mode is impossible:
        test    al, 1                           ; the rings stay in XMS and are reached with XMS block moves (V86 mode, a bit slower)
        jz      .real
        mov     byte [v86], 1
        mov     dword [vlin], 0                 ; the picture is written through FS = A000h
        mov     dword [sndcap], 32768           ; the sound ring lives in conventional memory
.real:
        mov     ax, [chunk]
        mov     [rdsz], ax
        mov     ax, [segraw]                    ; decode-ahead slots: raw buffer 0 + up to two more 64 KB buffers behind the load buffer
        mov     [qseg], ax
        mov     ax, [segld]
        add     ax, 800h
        cmp     byte [v86], 0
        je      .nv
        mov     [segrec], ax                    ; V86: a 64 KB record buffer and a 64 KB sound ring in conventional memory
        add     ax, 1000h
        mov     [segspkv], ax
        add     ax, 1000h
        mov     dx, ax
        cmp     dx, [2]
        ja      near die_mem
.nv:    mov     [qseg+2], ax
        add     ax, 1000h
        mov     [qseg+4], ax
        mov     cx, [qk]
        mov     ax, [2]                         ; end of memory (segment) from the PSP
        mov     dx, [qseg+2]
        add     dx, 1000h
        cmp     dx, ax
        jbe     .q1
        xor     cx, cx
        jmp     .qd
.q1:    mov     dx, [qseg+4]
        add     dx, 1000h
        cmp     dx, ax
        jbe     .qd
        cmp     cx, 1
        jbe     .qd
        mov     cx, 1
.qd:    mov     [qk], cx
        inc     cx
        mov     [qs], cx
.have:
        call    xms_init
        ; ---- files: sizes, the movie header ----
        mov     dx, moviename
        call    open_size
        mov     [movsize], eax
        mov     [st_mov+S_LIMIT], eax
        mov     dword [st_mov+S_FOFF], 0
        mov     [st_mov+S_HANDLE], bx
        push    ds                              ; a combined file? (24 bytes: 'SMVC', version, flags, movie offset/length, sound offset/length)
        mov     ds, [segld]
        xor     dx, dx
        mov     cx, 24
        mov     ah, 3Fh
        int     21h
        pop     ds
        jc      near die_io
        cmp     ax, 24
        jb      .plain
        push    ds
        mov     ds, [segld]
        cmp     dword [0], MAGICSMVC
        jne     .nocomb
        mov     eax, [8]
        mov     edx, [12]
        mov     ebp, [16]
        mov     ecx, [20]
        pop     ds
        mov     [st_mov+S_FOFF], eax            ; the movie is the region [movie offset, + movie length)
        mov     [movsize], edx
        mov     [st_mov+S_LIMIT], edx
        mov     [cspkoff], ebp
        mov     [cspklen], ecx
        jmp     .plain
.nocomb:pop     ds
.plain: mov     eax, [st_mov+S_FOFF]
        call    seek_to                         ; (bx = handle still)
        push    ds
        mov     ds, [segld]
        xor     dx, dx
        mov     cx, 16
        mov     ah, 3Fh
        int     21h
        pop     ds
        jc      near die_io
        cmp     ax, 16
        jne     near die_format
        mov     eax, [st_mov+S_FOFF]
        call    seek_to
        push    ds
        mov     ds, [segld]
        mov     eax, [0]
        movzx   edx, word [14]                  ; largest payload of any record
        pop     ds
        cmp     eax, MAGICSMV
        je      .magok
        cmp     eax, MAGICSMV2
        je      .magok
        cmp     eax, MAGICSMX1
        je      .crypt
        cmp     eax, MAGICSMX2
        jne     near die_format
.crypt: mov     byte [encr], 1                  ; salute edition: the file is XORed with the key from byte 4 on
        xor     dx, [swankey+4]                 ; (offset 14, 15 of the file -> key bytes 4, 5)
.magok: mov     eax, edx
        test    ax, ax
        jnz     .mp
        mov     eax, 65535
.mp:    add     eax, 11
        and     eax, 0FFFFFFFCh
        mov     [tail], eax                     ; mirror area after the ring: a record that wraps stays contiguous
        mov     dword [spksize], 0
        mov     dword [sndsz], 0
        cmp     byte [freerun], 0
        jne     .nospk
        cmp     byte [noaud], 0
        jne     .nospk
        cmp     dword [cspklen], 0
        je      .sepspk
        cmp     byte [spkexplicit], 0
        jne     .sepspk                         ; -a FILE overrides the sound inside a combined file
        push    edx                             ; the sound of a combined file: the same file opened again, its own file position
        mov     dx, moviename
        call    open_size
        mov     eax, [cspklen]
        mov     [st_snd+S_LIMIT], eax
        mov     eax, [cspkoff]
        mov     [st_snd+S_FOFF], eax
        mov     [st_snd+S_HANDLE], bx
        call    seek_to
        pop     edx
        mov     eax, [cspklen]
        mov     [spksize], eax
        jmp     .spkok
.sepspk:cmp     byte [spkname], 0
        je      .nospk
        mov     dx, spkname
        call    open_size
        mov     [st_snd+S_LIMIT], eax
        mov     dword [st_snd+S_FOFF], 0
        mov     [spksize], eax
        mov     [st_snd+S_HANDLE], bx
.spkok: mov     eax, [spksize]
        add     eax, 3
        and     eax, 0FFFFFFFCh
        cmp     eax, [sndcap]
        jbe     .sa
        mov     eax, [sndcap]
.sa:    cmp     eax, 4096
        jae     .sb
        mov     eax, 4096
.sb:    mov     [sndsz], eax
.nospk: ; ---- memory plan: budget -> sound ring, movie ring (+ mirror) ----
        call    xms_query                       ; [xmsfree] KB
        mov     eax, [cfgkb]
        movzx   edx, word [xmsfree]
        cmp     eax, edx
        jbe     .bk
        mov     eax, edx
.bk:    shl     eax, 10                         ; budget in bytes
        sub     eax, 2048                       ; keep 2 KB: the block is asked for in whole KB plus a few bytes, 'all that is free' must not ask for 1 KB too much
        jbe     near die_mem
        cmp     byte [v86], 0
        jne     .nsub                           ; (V86: the sound ring is not in XMS)
        sub     eax, [sndsz]
        jbe     near die_mem
.nsub:  sub     eax, [tail]
        jbe     near die_mem
        mov     ecx, [movsize]
        add     ecx, 3
        and     ecx, 0FFFFFFFCh                 ; the whole file (aligned)
        cmp     eax, ecx
        jb      .rs
        mov     eax, ecx                        ; the whole movie fits: ring = file, no wrap, no minimum size needed
        jmp     .rs2
.rs:    and     eax, 0FFFFFFFCh                 ; streaming: the ring must hold a couple of the largest records
        mov     edx, [tail]
        add     edx, edx
        add     edx, 4096
        cmp     eax, edx
        jb      near die_mem
.rs2:   mov     [movsz], eax
.try:   mov     eax, [movsz]
        add     eax, [tail]
        cmp     byte [v86], 0
        jne     .nadd
        add     eax, [sndsz]
.nadd:  add     eax, 16 + 1023
        shr     eax, 10
        mov     [needkb], ax
        call    xms_alloc                       ; CF set: the driver refused this size (fragmented XMS, EMM386 reserve, ...)
        jnc     .gotx
        mov     eax, [movsz]                    ; ask for a little less: 1/16 of the ring (at least 16 KB), while the ring stays big enough
        mov     edx, eax
        shr     edx, 4
        cmp     edx, 16384
        jae     .st
        mov     edx, 16384
.st:    sub     eax, edx
        jbe     near die_mem
        and     eax, 0FFFFFFFCh
        mov     edx, [tail]
        add     edx, edx
        add     edx, 4096
        cmp     eax, edx
        jb      near die_mem
        mov     [movsz], eax
        jmp     .try
.gotx:  mov     eax, [movsz]
        shr     eax, 2                          ; low-water mark: a quarter of the ring, at most 192 KB
        cmp     eax, 196608
        jbe     .lw
        mov     eax, 196608
.lw:    mov     [lowwater], eax
        cmp     byte [v86], 0
        jne     .nu
        call    unreal_on
.nu:
        ; ---- the two streams ----
        mov     eax, [xmsaddr]
        cmp     byte [v86], 0
        je      .b1
        xor     eax, eax                        ; V86: offsets inside the XMS block, not linear addresses
.b1:    mov     [st_mov+S_BASE], eax
        mov     [mvbase], eax
        mov     eax, [movsz]
        mov     [st_mov+S_SIZE], eax
        mov     eax, [tail]
        mov     [st_mov+S_TAIL], eax
        cmp     dword [sndsz], 0
        je      .nos
        mov     eax, [xmsaddr]
        add     eax, [movsz]
        add     eax, [tail]
        cmp     byte [v86], 0
        je      .b2
        xor     eax, eax                        ; V86: offset 0 of the conventional sound-ring segment
.b2:    mov     [st_snd+S_BASE], eax
        mov     [spkbase], eax
        mov     eax, [sndsz]
        mov     [st_snd+S_SIZE], eax
.nos:   ; ---- prefill: the movie header + palette + the first records, then the start of the sound ----
        mov     di, st_mov
        mov     eax, [prefill]
        cmp     eax, [movsz]
        jbe     .pf1
        mov     eax, [movsz]
.pf1:   cmp     eax, [movsize]                  ; (never ask for more than the file has)
        jbe     .pf1b
        mov     eax, [movsize]
.pf1b:  mov     ecx, eax
        call    preload
        jc      near die_io
        call    parse_movie
        mov     eax, [mvfirst]                  ; consume the header + palette
        mov     [st_mov+S_ROFF], eax
        mov     [st_mov+S_RD], eax
        cmp     dword [sndsz], 0
        je      .snd0
        mov     di, st_snd
        mov     eax, [sndprefill]
        cmp     eax, [sndsz]
        jbe     .pf2
        mov     eax, [sndsz]
.pf2:   cmp     eax, [spksize]
        jbe     .pf2b
        mov     eax, [spksize]
.pf2b:  mov     ecx, eax
        call    st_need
        jc      near die_spk
        call    audio_open
.snd0:
        mov     eax, [st_mov+S_WR]
        mov     [prewr], eax
        mov     dword [nreads], 0               ; the prefill does not count as "background" loading
        mov     dword [nstall], 0
        mov     dword [forced], 0
        mov     dword [readms], 0
        mov     dword [readmax], 0
        mov     dword [nbytes], 0
        call    video_on
        cmp     byte [aon], 0
        je      .t
        call    audio_rewind
        call    audio_hw_on
        jmp     .go
.t:     call    timer_on
.go:    call    play
        call    shutdown
        call    print_plan
        call    print_stats
        mov     ax, 4C00h
        int     21h

; ============================================================================ errors
die_v86:        mov dx, msg_v86
                jmp die
die_noext:       mov dx, msg_noext
                jmp die
die_a20:        mov dx, msg_a20
                jmp die
die_noxms:      mov dx, msg_noxms
                jmp die
die_open:       mov dx, msg_open
                jmp die
die_io:         mov dx, msg_io
                jmp die
die_format:     mov dx, msg_format
                jmp die
die_size:       mov dx, msg_size
                jmp die
die_mem:        call shutdown
                mov dx, msg_mem
                mov ah, 9
                int 21h
                mov dx, msg_mem2
                call print_str
                movzx eax, word [xmsfree]
                call print_dec
                mov dx, msg_mem3
                call print_str
                mov eax, [tail]
                mov edx, eax
                add eax, eax
                add eax, edx
                add eax, 4096
                cmp byte [v86], 0
                jne .nsn
                add eax, [sndsz]
.nsn:           shr eax, 10
                inc eax
                call print_dec
                mov dx, msg_mem4
                call print_str
                mov ax, 4C01h
                int 21h
die_spk:        mov dx, msg_spk
                jmp die
die_corrupt:    mov dx, msg_corrupt
                jmp die
die_help:       mov dx, msg_usage
                jmp die
die:            push dx
                call shutdown
                pop dx
                mov ah, 9
                int 21h
                mov ax, 4C01h
                int 21h

; ============================================================================ command line
parse_cmdline:
        mov     si, 81h
        xor     ch, ch
        mov     cl, [80h]
.next:  test    cx, cx
        jz      near .done
        lodsb
        dec     cx
        cmp     al, ' '
        je near .next
        cmp     al, 0Dh
        je near .done
        cmp     al, '/'
        je near .sw
        cmp     al, '-'
        je near .sw
        mov     di, moviename
        mov     byte [moviegiven], 1
        call    .copy
        jmp     .next
.sw:    test    cx, cx
        jz      near .done
        lodsb
        dec     cx
        or      al, 20h
        cmp     al, 'l'
        jne near .f1
        mov     byte [loopflag], 1
        jmp     .next
.f1:    cmp     al, 'f'
        jne near .a1
        mov     byte [freerun], 1
        jmp     .next
.a1:    cmp     al, 'm'
        jne     .c1
        call    .num
        mov     [ba_mem_kb], bx                 ; text mode: the same budget, exactly as given
        movzx   eax, bx
        cmp     eax, 256
        jae     .m2
        mov     eax, 256                        ; at least 256 KB
.m2:    mov     [cfgkb], eax
        jmp     .next
.c1:    cmp     al, 'c'
        jne     .a2
        call    .num
        cmp     bx, 2
        jae     .c2
        mov     bx, 2
.c2:    cmp     bx, 32
        jbe     .c3
        mov     bx, 32
.c3:    shl     bx, 10
        mov     [chunk], bx
        mov     [amax], bx
        jmp     .next
.a2:    cmp     al, 'p'
        jne     .n2
        call    .num
        movzx   eax, bx
        shl     eax, 10
        mov     [prefill], eax
        jmp     .next
.n2:    cmp     al, 'k'
        jne     .n2b
        call    .num
        cmp     bx, 2
        jbe     .q2
        mov     bx, 2
.q2:    mov     [qk], bx
        jmp     .next
.n2b:   cmp     al, 'd'
        jne     .n3
        mov     byte [nodrop], 1
        jmp     .next
.n3:    cmp     al, 'v'
        jne     .n4
        mov     byte [nosync], 1
        jmp     .next
.n4:    cmp     al, 'n'
        jne     .n5
        mov     byte [noaud], 1
        jmp     .next
.n5:    cmp     al, 'q'
        jne     .s5
        mov     byte [qflag], 1
        jmp     .next
.s5:    cmp     al, 's'                         ; text-mode engine only: mem-save
        jne     .h5
        mov     byte [ba_sopt], 1
        jmp     .next
.h5:    cmp     al, 'h'                         ; text-mode engine only: audio at half rate
        jne     .t5
        mov     byte [ba_amode], 1
        jmp     .next
.t5:    cmp     al, 't'                         ; text-mode engine only: audio at 2/3 rate
        jne     .a3
        mov     byte [ba_amode], 2
        jmp     .next
.a3:    cmp     al, 'a'
        jne near die_help
.sk:    test    cx, cx
        jz      near .done
        lodsb
        dec     cx
        cmp     al, ' '
        je near .sk
        cmp     al, 0Dh
        je near .done
        mov     di, spkname
        mov     byte [spkexplicit], 1
        call    .copy
        jmp     .next
.num:   xor     bx, bx                          ; ':' or spaces, then decimal digits -> BX
.n1:    jcxz    .nd
        lodsb
        dec     cx
        cmp     al, ':'
        je      .n1
        cmp     al, ' '
        je      .n1
        cmp     al, '0'
        jb      .nend
        cmp     al, '9'
        ja      .nend
        sub     al, '0'
        movzx   ax, al
        imul    bx, bx, 10
        add     bx, ax
        jmp     .n1
.nend:  dec     si                              ; give the terminator back
        inc     cx
.nd:    ret
.copy:  stosb                                   ; token starting with AL -> [DI], zero terminated
.cl:    jcxz    .ce
        lodsb
        dec     cx
        cmp     al, ' '
        je near .ce
        cmp     al, 0Dh
        je near .ce
        stosb
        jmp     .cl
.ce:    xor     al, al
        stosb
        ret
.done:  ret

first_smv:                                      ; no file on the command line: the first *.SMV of the current directory (the combined file of the Movie Maker)
        cmp     byte [moviegiven], 0
        jne     .x
        mov     ah, 1Ah                         ; our own DTA (the default one is the command line)
        mov     dx, dta
        int     21h
        mov     ah, 4Eh
        xor     cx, cx
        mov     dx, pat_smv
        int     21h
        jc      .x
        mov     si, dta+1Eh
        mov     di, moviename
.c:     lodsb
        stosb
        test    al, al
        jnz     .c
.x:     ret

default_spk:                                    ; no -a and no -n: FILE.SPK next to the movie, when it exists
        cmp     byte [noaud], 0
        jne     .x
        cmp     byte [spkname], 0
        jne     .x
        mov     si, moviename
        mov     di, spkname
        xor     dx, dx                          ; position of the last '.' of the file name part
.c:     lodsb
        test    al, al
        jz      .e
        cmp     al, '\'
        jne     .a
        xor     dx, dx
        jmp     .st
.a:     cmp     al, '.'
        jne     .st
        mov     dx, di
.st:    stosb
        jmp     .c
.e:     test    dx, dx
        jz      .app
        mov     di, dx
.app:   mov     si, ext_spk
        movsw
        movsw
        movsb
        mov     dx, spkname
        mov     ax, 3D00h
        int     21h
        jc      .no
        mov     bx, ax
        mov     ah, 3Eh
        int     21h
.x:     ret
.no:    mov     byte [spkname], 0
        ret

; ============================================================================ loading screen (Touhou style, as in BADAPPLE.COM)
; text mode, 8-dot cells, 30 half-glyphs of a blessing uploaded to characters 80h.., two rows of 15 cells at the lower right that light
; up as the movie is loaded, a breathing red 'NowLoading...', SPACE toggles a gray background (easter egg), -q = the other blessing.
ldscreen:
        push    di
        push    si
        call    vidinit
        call    kanjiup
        call    drawload
        mov     byte [curlet], 0
        mov     byte [lastph], 0FFh
        pop     si
        pop     di
        ret

vidinit:
        mov     ax, 0003h
        int     10h
        mov     ax, 1003h                       ; blink off: bit 7 of the attribute = bright background
        xor     bl, bl
        int     10h
        mov     ah, 01h                         ; cursor off
        mov     cx, 2000h
        int     10h
        mov     dx, 3CCh                        ; 25 MHz dot clock
        in      al, dx
        and     al, 0F3h
        mov     dx, 3C2h
        out     dx, al
        mov     dx, 3C4h                        ; 8-dot chars
        mov     al, 01h
        out     dx, al
        inc     dx
        in      al, dx
        or      al, 01h
        out     dx, al
        mov     dx, 3DAh                        ; pel panning 0
        in      al, dx
        mov     dx, 3C0h
        mov     al, 33h
        out     dx, al
        xor     al, al
        out     dx, al
        mov     si, dac12                       ; 12-level red ramp into free DAC registers
        mov     cx, 12
.dac:   lodsb
        mov     dx, 3C8h
        out     dx, al
        inc     dx
        lodsb
        out     dx, al
        lodsb
        out     dx, al
        lodsb
        out     dx, al
        loop    .dac
        ret

kanjiup:                                        ; 30 half-glyphs into the character generator, characters 80h-9Dh
        push    es
        mov     dx, 3C4h
        mov     ax, 0402h
        out     dx, ax
        mov     ax, 0604h
        out     dx, ax
        mov     dx, 3CEh
        mov     ax, 0204h
        out     dx, ax
        mov     ax, 0005h
        out     dx, ax
        mov     ax, 0406h
        out     dx, ax
        mov     ax, 0A000h
        mov     es, ax
        mov     di, 80h*32
        mov     si, kanjifont
        cmp     byte [qflag], 0
        je      .ksel
        mov     si, kanjifont2
.ksel:  mov     cx, 30
.g:     movsw
        movsw
        movsw
        movsw
        movsw
        movsw
        movsw
        movsw
        add     di, 16
        loop    .g
        mov     dx, 3C4h
        mov     ax, 0302h
        out     dx, ax
        mov     ax, 0204h
        out     dx, ax
        mov     dx, 3CEh
        mov     ax, 0004h
        out     dx, ax
        mov     ax, 1005h
        out     dx, ax
        mov     ax, 0E06h
        out     dx, ax
        pop     es
        ret

drawload:
        push    es
        mov     ax, 0B800h
        mov     es, ax
        mov     di, (18*80+49)*2                ; blessing, top row (15 cells, dark gray = not yet lit)
        mov     al, 80h
        mov     ah, 08h
        mov     cx, 15
.k1:    stosw
        inc     al
        loop    .k1
        mov     di, (19*80+49)*2                ; bottom row
        mov     al, 8Fh
        mov     cx, 15
.k2:    stosw
        inc     al
        loop    .k2
        mov     di, (20*80+56)*2                ; NowLoading...
        mov     si, nltext
        mov     ah, 01h
        mov     cx, 13
.n:     lodsb
        stosw
        loop    .n
        mov     di, (24*80)*2                   ; the stamp, black on black: it shows up when SPACE turns the background gray
        mov     si, swankey
        xor     ah, ah
        mov     cx, 10
.w:     lodsb
        stosw
        loop    .w
        pop     es
        ret

; one call per disk read of the start-up load: SPACE easter egg, breathing text, light the columns reached (DI = movie ring)
load_progress:
        push    es
        mov     ah, 01h
        int     16h
        jz      .nokey
        mov     ah, 00h
        int     16h
        cmp     al, 27
        jne     .sp
        jmp     near die_esc                    ; ESC while loading: quit
.sp:    cmp     al, ' '
        jne     .nokey
        xor     byte [bgbase], 70h
        mov     ax, 0B800h
        mov     es, ax
        mov     bx, 1
        mov     cx, 2000
.rebg:  mov     al, [es:bx]
        and     al, 0Fh
        or      al, [bgbase]
        mov     [es:bx], al
        add     bx, 2
        loop    .rebg
.nokey: mov     ax, 0040h                       ; breathing NowLoading (12 reds, 32 phases, from the BIOS tick)
        mov     es, ax
        mov     ax, [es:006Ch]
        and     al, 31
        cmp     al, [lastph]
        je      .nblk
        mov     [lastph], al
        mov     bl, al
        xor     bh, bh
        mov     ah, [breath32+bx]
        or      ah, [bgbase]
        mov     bx, (20*80+56)*2+1
        push    ax
        mov     ax, 0B800h
        mov     es, ax
        pop     ax
        mov     cx, 13
.bl:    mov     [es:bx], ah
        add     bx, 2
        loop    .bl
.nblk:  mov     eax, [di+S_WR]                  ; columns lit = 15 * loaded / wanted
        imul    eax, 15
        xor     edx, edx
        mov     ecx, [pltarget]
        test    ecx, ecx
        jz      .all
        div     ecx
        cmp     eax, 15
        jbe     .lt
.all:   mov     eax, 15
.lt:    movzx   ecx, byte [curlet]
        cmp     ecx, eax
        jae     .done
        call    lightone
        jmp     .lt
.done:  pop     es
        ret

lightone:                                       ; column [curlet] of both rows turns bright white
        push    eax
        push    bx
        push    es
        movzx   bx, byte [curlet]
        shl     bx, 1
        mov     ax, 0B800h
        mov     es, ax
        mov     al, 0Fh
        or      al, [bgbase]
        mov     [es:bx+(18*80+49)*2+1], al
        mov     [es:bx+(19*80+49)*2+1], al
        inc     byte [curlet]
        pop     es
        pop     bx
        pop     eax
        ret

die_esc:                                        ; quit from the loading screen
        call    shutdown
        mov     ax, 4C00h
        int     21h

; ============================================================================ DOS helpers
print_str:                                      ; DX -> '$' string
        mov     ah, 9
        int     21h
        ret

print_dec:                                      ; print EAX unsigned decimal
        push    eax
        push    ebx
        push    ecx
        push    edx
        mov     ebx, 10
        xor     cx, cx
.d1:    xor     edx, edx
        div     ebx
        push    dx
        inc     cx
        test    eax, eax
        jnz near .d1
.d2:    pop     dx
        add     dl, '0'
        mov     ah, 2
        int     21h
        loop    .d2
        pop     edx
        pop     ecx
        pop     ebx
        pop     eax
        ret


open_size:                                      ; DX -> name; returns EAX = size, BX = handle (file position back at 0)
        mov     ax, 3D00h
        int     21h
        jc      near die_open
        mov     bx, ax
        mov     ax, 4202h                       ; seek to the end: DX:AX = size
        xor     cx, cx
        xor     dx, dx
        int     21h
        jc      near die_io
        shl     edx, 16
        mov     dx, ax
        mov     eax, edx                        ; hmm: EDX = (DX << 16) | AX
        push    eax
        mov     ax, 4200h
        xor     cx, cx
        xor     dx, dx
        int     21h
        pop     eax
        ret

seek_to:                                        ; file position of handle BX := EAX (BX preserved)
        mov     ecx, eax
        shr     ecx, 16
        mov     dx, ax
        mov     ax, 4200h
        int     21h
        jc      near die_io
        ret

; ============================================================================ streams (ring buffers in extended memory)
; A stream = one file read through a ring of S_SIZE bytes at linear address S_BASE. WR/RD are running byte counters, WOFF/ROFF the
; ring offsets of the producer and the consumer. The movie stream has a MIRROR of S_TAIL bytes behind the ring (the first bytes of
; the ring are written twice) so a record that straddles the end is still contiguous. DI = the stream structure.
S_HANDLE        equ 0                           ; dw
S_BASE          equ 2                           ; dd
S_SIZE          equ 6                           ; dd (multiple of 4)
S_TAIL          equ 10                          ; dd
S_WR            equ 14                          ; dd
S_RD            equ 18                          ; dd
S_WOFF          equ 22                          ; dd
S_ROFF          equ 26                          ; dd
S_EOF           equ 30                          ; db
S_LIMIT         equ 32                          ; dd   bytes of this stream (a combined file holds two streams: never read past the end of one)
S_FOFF          equ 36                          ; dd   file offset of the start of the stream (0 for a plain file)

st_free:                                        ; EAX = free bytes in the ring
        mov     eax, [di+S_WR]
        sub     eax, [di+S_RD]
        neg     eax
        add     eax, [di+S_SIZE]
        ret

; one disk read of up to [chunk] bytes into the ring; CF set when nothing was read (end of file or ring full)
st_fill:
        cmp     byte [di+S_EOF], 0
        jne     near .no
        call    st_free
        and     eax, 0FFFFFFFCh
        movzx   ecx, word [rdsz]
        cmp     eax, ecx
        jae     .n
        mov     ecx, eax
.n:     mov     eax, [di+S_LIMIT]
        sub     eax, [di+S_WR]                  ; bytes left in this stream
        ja      .left
        mov     byte [di+S_EOF], 1
        jmp     near .no
.left:  cmp     ecx, eax
        jbe     .lim
        mov     ecx, eax
.lim:   test    ecx, ecx
        jz      near .no
        mov     [fbytes], cx
        mov     eax, [mstick]
        mov     [ft0], eax
        mov     bx, [di+S_HANDLE]
        push    ds
        mov     ds, [segld]
        xor     dx, dx
        mov     ah, 3Fh
        int     21h                             ; CX = bytes wanted
        pop     ds
        jc      near die_io
        mov     [fgot], ax
        or      ax, ax
        jnz     .got
        mov     byte [di+S_EOF], 1
        jmp     near .no
.got:   cmp     byte [encr], 0
        je      .nocr
        cmp     di, st_mov
        jne     .nocr
        call    decrypt_buf                     ; salute edition: XOR with the key before the bytes go into the ring
.nocr:  cmp     byte [v86], 0
        je      .flat
        cmp     di, st_mov
        jne     .sndv
        call    xm_fill                         ; V86: XMS block moves into the movie ring
        jmp     near .m2
.sndv:  mov     ax, [segspkv]
        mov     fs, ax                          ; V86: the sound ring is a conventional segment
.flat:  push    di
        movzx   ecx, word [fgot]
        add     ecx, 3
        and     ecx, 0FFFFFFFCh                 ; bytes to store (a multiple of 4)
        mov     ebx, [di+S_WOFF]
        mov     edx, [di+S_SIZE]
        mov     ebp, [di+S_BASE]
        push    ds
        mov     ds, [segld]
        xor     si, si
        mov     eax, edx
        sub     eax, ebx                        ; room before the end of the ring
        cmp     eax, ecx
        jae     .one
        sub     ecx, eax                        ; the second run starts at the ring start
        push    ecx
        mov     ecx, eax
        mov     edi, ebx
        add     edi, ebp
        call    st_copy
        pop     ecx
        mov     edi, ebp
        call    st_copy
        jmp     .cd
.one:   mov     edi, ebx
        add     edi, ebp
        call    st_copy
.cd:    pop     ds
        pop     di
        movzx   ecx, word [fgot]                ; the first bytes of the ring are mirrored behind its end
        add     ecx, 3
        and     ecx, 0FFFFFFFCh
        mov     ebx, [di+S_WOFF]
        mov     eax, [di+S_SIZE]
        sub     eax, ebx
        cmp     eax, ecx
        jb      .m1
        mov     eax, ecx
.m1:    push    ecx
        push    eax
        call    st_mirror                       ; EBX = start, EAX = length
        pop     eax
        pop     ecx
        sub     ecx, eax
        jbe     .m2
        mov     eax, ecx
        xor     ebx, ebx
        call    st_mirror
.m2:
        movzx   eax, word [fgot]
        add     [di+S_WR], eax
        mov     ebx, [di+S_WOFF]
        add     ebx, eax
        cmp     ebx, [di+S_SIZE]
        jb      .ok
        sub     ebx, [di+S_SIZE]
.ok:    mov     [di+S_WOFF], ebx
        mov     eax, [mstick]                   ; statistics + the read-time estimate used by bg_load
        sub     eax, [ft0]
        add     [readms], eax
        cmp     eax, [readmax]
        jbe     .nx
        mov     [readmax], eax
.nx:    mov     edx, [estms]
        mov     ecx, edx
        shr     ecx, 3
        sub     edx, ecx                        ; the estimate decays slowly ...
        cmp     eax, edx
        jbe     .e1
        mov     edx, eax                        ; ... and jumps to a slower read at once
.e1:    mov     [estms], edx
        mov     eax, [mstick]
        sub     eax, [ft0]
        call    adapt_est
        inc     dword [nreads]
        movzx   eax, word [fgot]
        add     [nbytes], eax
        clc
        ret
.no:    stc
        ret

; the movie of the salute edition is XORed with the 10-byte key 'Swan@0x557' (repeating, by file offset) from byte 4 on, like the stamp of the
; original BADAPPLE player. The DOS buffer (FGOT bytes) holds file bytes [S_WR, S_WR + FGOT): XOR it dword-wise with the 20-byte pattern (the key twice).
decrypt_buf:
        push    ds
        mov     eax, [di+S_WR]
        push    eax
        shr     eax, 2
        xor     edx, edx
        mov     ecx, 5
        div     ecx                             ; EDX = index of the first dword in the 5-dword pattern
        movzx   ecx, word [fgot]
        shr     ecx, 2
        mov     ds, [segld]
        xor     si, si
        test    ecx, ecx
        jz      .tail
.l:     mov     eax, [cs:swankey+edx*4]
        xor     [si], eax
        add     si, 4
        inc     edx
        cmp     edx, 5
        jb      .nw
        xor     edx, edx
.nw:    dec     ecx
        jnz     .l
.tail:  pop     eax                             ; EAX = file position of the buffer
        movzx   ecx, word [cs:fgot]
        mov     ebx, ecx
        and     ebx, 0FFFFFFFCh                 ; the 1..3 bytes behind the last whole dword (end of the file only): byte by byte
        add     eax, ebx
        and     ecx, 3
        jz      .first
.tb:    push    eax
        push    ecx
        xor     edx, edx
        mov     ecx, 10
        div     ecx                             ; EDX = offset mod 10
        mov     al, [cs:swankey+edx]
        xor     [si], al
        inc     si
        pop     ecx
        pop     eax
        inc     eax
        dec     ecx
        jnz     .tb
.first: cmp     dword [cs:di+S_WR], 0           ; the first four bytes of the file (the magic) are not encrypted: undo the XOR there
        jne     .done
        mov     eax, [cs:swankey]
        xor     [0], eax
.done:  pop     ds
        ret

; learned disk model: predicted ms of a read of K KB = (1500 us + [usKB] * K) * [rmul] / 256 / 1000. After each read: slower than predicted ->
; the multiplier grows by 25 %, otherwise it relaxes by 1/64 back to 1.0.   EAX = measured ms
adapt_est:
        push    eax
        movzx   ebx, word [fgot]
        shr     ebx, 10
        jnz     .k
        inc     ebx
.k:     mov     eax, [usKB]
        imul    eax, ebx
        add     eax, 1500
        imul    eax, [rmul]
        shr     eax, 8
        xor     edx, edx
        mov     ecx, 1000
        div     ecx
        inc     eax                             ; predicted ms (rounded up)
        pop     edx                             ; measured
        cmp     edx, eax
        jbe     .fit
        mov     eax, [rmul]
        mov     ecx, eax
        shr     ecx, 2
        add     eax, ecx
        cmp     eax, 1024
        jbe     .s
        mov     eax, 1024
.s:     mov     [rmul], eax
        ret
.fit:   mov     eax, [rmul]
        mov     ecx, eax
        shr     ecx, 6
        sub     eax, ecx
        cmp     eax, 256
        jae     .s2
        mov     eax, 256
.s2:    mov     [rmul], eax
        ret

; the biggest read (32/16/8/4 KB, at most [amax]) expected to finish inside the slack with 25 % margin and to fit the free ring space.
; in: DI = ring, EAX = slack in ms.  out: ECX = bytes (0 = nothing fits)
pick_size:
        mov     [pslack], eax
        call    st_free
        mov     [pfree], eax
        mov     ebx, 32
.t:     mov     eax, ebx
        shl     eax, 10
        movzx   edx, word [amax]
        cmp     eax, edx
        ja      .sm
        cmp     eax, [pfree]
        ja      .sm
        mov     eax, [usKB]
        imul    eax, ebx
        add     eax, 1500
        imul    eax, [rmul]
        shr     eax, 8
        xor     edx, edx
        mov     ecx, 1000
        div     ecx
        inc     eax
        mov     edx, eax
        shr     edx, 2
        add     eax, edx
        cmp     eax, [pslack]
        jb      .use
.sm:    shr     ebx, 1
        cmp     ebx, 4
        jae     .t
        xor     ecx, ecx
        ret
.use:   mov     ecx, ebx
        shl     ecx, 10
        ret

; ECX bytes (multiple of 4) from DS:SI to the linear address EDI (FS), advancing both
st_copy:
        shr     ecx, 2
        jz      .z
.l:     mov     eax, [si]
        mov     [fs:edi], eax
        add     si, 4
        add     edi, 4
        dec     ecx
        jnz     .l
.z:     ret

; the part of ring bytes [EBX, EBX+EAX) that lies inside the first [tail] bytes is copied behind the ring end
st_mirror:
        mov     ecx, [di+S_TAIL]
        sub     ecx, ebx
        jbe     .z
        cmp     ecx, eax
        jbe     .l0
        mov     ecx, eax
.l0:    shr     ecx, 2
        jz      .z
        mov     esi, [di+S_BASE]
        add     esi, ebx
        mov     edx, esi
        add     edx, [di+S_SIZE]
.l:     mov     eax, [fs:esi]
        mov     [fs:edx], eax
        add     esi, 4
        add     edx, 4
        dec     ecx
        jnz     .l
.z:     ret

; make sure ECX bytes are available (reading blocks until they are); CF set at the end of the file
st_need:
.l:     mov     eax, [di+S_WR]
        sub     eax, [di+S_RD]
        cmp     eax, ecx
        jae     .ok
        cmp     byte [di+S_EOF], 0
        jne     .no
        push    ecx
        inc     dword [nstall]
        call    st_fill
        pop     ecx
        jnc     .l
.no:    stc
        ret
.ok:    clc
        ret

; the start-up load: ECX bytes, 32 KB reads, one dot per 128 KB (the viewer waits here, nothing is playing yet)
get_ticks:                                      ; BIOS tick counter (18.2 Hz)
        push    es
        mov     ax, 40h
        mov     es, ax
        mov     eax, [es:6Ch]
        pop     es
        ret

preload:
        mov     [pltarget], ecx
        call    ldscreen
        call    load_progress
        mov     ax, [rdsz]
        mov     [chunk0], ax
        mov     word [rdsz], 32768
        call    get_ticks
        mov     [pt0], eax
        mov     dword [pldots], 0
.l:     mov     eax, [di+S_WR]
        sub     eax, [di+S_RD]
        cmp     eax, [pltarget]
        jae     .ok
        cmp     byte [di+S_EOF], 0
        jne     .no
        call    st_fill
        jc      .no
        call    load_progress
        jmp     .l
.ok:    mov     byte [plerr], 0
        jmp     .x
.no:    mov     byte [plerr], 1
.x:     mov     ax, [chunk0]
        mov     [rdsz], ax
        call    get_ticks
        sub     eax, [pt0]
        cmp     eax, 3
        jb      .nspd                           ; too short to measure: keep the default (1 MB/s)
        cmp     eax, 100000
        ja      .nspd
        mov     ecx, [di+S_WR]
        shr     ecx, 10
        cmp     ecx, 64
        jb      .nspd
        imul    eax, 54925                      ; ticks * 54.925 ms in microseconds
        xor     edx, edx
        div     ecx                             ; microseconds per KB
        cmp     eax, 100
        jae     .s1
        mov     eax, 100
.s1:    cmp     eax, 20000
        jbe     .s2
        mov     eax, 20000
.s2:    mov     [usKB], eax
.nspd:  cmp     byte [plerr], 0                 ; CF = error
        je      .okr
        stc
        ret
.okr:   clc
        ret

; consume ECX bytes at the consumer position
st_eat:
        add     [di+S_RD], ecx
        mov     eax, [di+S_ROFF]
        add     eax, ecx
        cmp     eax, [di+S_SIZE]
        jb      .w
        sub     eax, [di+S_SIZE]
.w:     mov     [di+S_ROFF], eax
        ret

; back to the start of the stream: from the ring when the start is still in it, otherwise from the disk again.
; EAX = offset of the first byte to consume (after the header)
st_restart:
        push    eax
        mov     eax, [di+S_WR]
        cmp     eax, [di+S_SIZE]
        ja      .disk                           ; wrapped: the beginning is gone
        pop     eax
        mov     [di+S_ROFF], eax
        mov     [di+S_RD], eax
        ret
.disk:  mov     bx, [di+S_HANDLE]
        mov     eax, [di+S_FOFF]
        call    seek_to
        xor     eax, eax
        mov     [di+S_WR], eax
        mov     [di+S_RD], eax
        mov     [di+S_WOFF], eax
        mov     [di+S_ROFF], eax
        mov     byte [di+S_EOF], 0
        mov     ecx, [rprefill]
        cmp     di, st_snd
        jne     .p
        mov     ecx, [sndprefill]
.p:     cmp     ecx, [di+S_SIZE]
        jbe     .q
        mov     ecx, [di+S_SIZE]
        mov     ecx, [di+S_SIZE]
.q:     cmp     di, st_snd
        je      .q2
        cmp     ecx, [movsize]
        jbe     .q3
        mov     ecx, [movsize]
        jmp     .q3
.q2:    cmp     ecx, [spksize]
        jbe     .q3
        mov     ecx, [spksize]
.q3:    call    st_need
        pop     eax
        mov     [di+S_ROFF], eax
        mov     [di+S_RD], eax
        ret

; background loading: at most ONE chunk read per call, only when it cannot make the next frame late (the read-time estimate
; must fit before [due]), or when the movie ring is running low (then it is read at once). Sound first when it is below half full.
bg_no:   ret
bg_load:
        cmp     byte [freerun], 0
        jne     near bg_no
        mov     di, st_mov                      ; forced: the movie ring is nearly empty
        mov     eax, [di+S_WR]
        sub     eax, [di+S_RD]
        cmp     eax, [lowwater]
        jae     .timed
        cmp     byte [di+S_EOF], 0
        jne     .timed
        inc     dword [forced]
        call    st_fill
        ret
.timed: mov     eax, [due]
        sub     eax, [mstick]                   ; time left before the next frame is due
        jle     near bg_no
bg_fit:                                         ; EAX = ms available: one read that fits (sound ring first when below half)
        mov     [bslack], eax
        cmp     byte [aon], 0
        je      .mov
        mov     di, st_snd                      ; the sound ring first, when below half
        cmp     byte [di+S_EOF], 0
        jne     .mov
        mov     eax, [di+S_WR]
        sub     eax, [di+S_RD]
        mov     edx, [di+S_SIZE]
        shr     edx, 1
        cmp     eax, edx
        jae     .mov
        mov     eax, [bslack]
        call    pick_size
        test    ecx, ecx
        jz      .no
        mov     [rdsz], cx
        call    st_fill
        jmp     .rest
.mov:   mov     di, st_mov
        cmp     byte [di+S_EOF], 0
        jne     .no
        mov     eax, [bslack]
        call    pick_size                       ; adaptive size: what the measured disk speed says fits the slack
        test    ecx, ecx
        jz      .no
        mov     [rdsz], cx
        call    st_fill
.rest:  mov     ax, [chunk]
        mov     [rdsz], ax
.no:    ret

print_plan:                                     ; one line: how the memory is used
        mov     dx, msg_plan1
        call    print_str
        mov     eax, [movsz]
        shr     eax, 10
        call    print_dec
        mov     dx, msg_plan2
        call    print_str
        mov     eax, [movsize]
        cmp     eax, [movsz]
        mov     dx, msg_resident
        jbe     .r
        mov     dx, msg_stream
.r:     call    print_str
        mov     eax, [sndsz]
        shr     eax, 10
        call    print_dec
        mov     dx, msg_plan3
        call    print_str
        movzx   eax, word [chunk]
        shr     eax, 10
        call    print_dec
        mov     dx, msg_plan3b
        call    print_str
        movzx   eax, word [xmsfree]
        call    print_dec
        mov     dx, msg_plan4
        call    print_str
        cmp     byte [v86], 0
        je      .nv
        mov     dx, msg_v86n
        call    print_str
.nv:    cmp     byte [xmsown], 0
        je      .nx
        mov     dx, msg_xi1
        call    print_str
        mov     dx, msg_xi2
        cmp     byte [a20meth], 1
        je      .xm
        mov     dx, msg_xi3
        cmp     byte [a20meth], 2
        je      .xm
        mov     dx, msg_xi4
        cmp     byte [a20meth], 3
        je      .xm
        mov     dx, msg_xi5
.xm:    call    print_str
        mov     dx, msg_xi6
        call    print_str
.nx:    jmp     print_disk

print_disk:                                     ; measured disk speed and the reading the movie still needs while playing
        mov     dx, msg_dm1
        call    print_str
        mov     eax, 1000000
        xor     edx, edx
        div     dword [usKB]
        call    print_dec
        mov     eax, [movsize]
        sub     eax, [prewr]
        jbe     .res
        xor     edx, edx
        div     dword [nframes]
        mov     ecx, eax                        ; bytes still to read per frame
        mov     eax, ecx
        imul    eax, [usKB]
        shr     eax, 10
        mov     ebx, ecx
        imul    ebx, 1500
        shr     ebx, 14
        add     eax, ebx                        ; microseconds per frame (about one call per 16 KB)
        mov     [dmus], eax
        mov     dx, msg_dm2
        call    print_str
        mov     eax, [dmus]
        xor     edx, edx
        mov     ecx, 100
        div     ecx
        xor     edx, edx
        mov     ecx, 10
        div     ecx
        push    edx
        call    print_dec
        mov     dl, '.'
        mov     ah, 2
        int     21h
        pop     eax
        call    print_dec
        mov     dx, msg_dm3
        call    print_str
        mov     eax, 1000
        xor     edx, edx
        movzx   ecx, word [fps]
        div     ecx
        call    print_dec
        mov     dx, msg_dm4
        call    print_str
        mov     eax, 1000000
        xor     edx, edx
        movzx   ecx, word [fps]
        div     ecx                             ; frame time in us
        mov     ebx, [dmus]
        add     ebx, ebx
        cmp     ebx, eax
        jbe     .nw
        mov     dx, msg_dmw                     ; reading alone needs more than half of each frame
        call    print_str
.nw:    mov     dx, msg_crlf
        jmp     print_str
.res:   mov     dx, msg_dm5
        call    print_str
        mov     dx, msg_crlf
        jmp     print_str

; ============================================================================ V86 mode: XMS block moves
; move structure: dd length, dw source handle, dd source offset, dw destination handle, dd destination offset (handle 0 = seg:off)
xm_get:                                         ; ring offset EAX, length ECX -> conventional DX:BX
        pushad
        add     ecx, 1
        and     ecx, 0FFFFFFFEh
        cmp     ecx, 2
        jae     .l
        mov     ecx, 2
.l:     mov     [xmb], ecx
        mov     [xmb+6], eax
        mov     ax, [xmsh]
        mov     [xmb+4], ax
        mov     word [xmb+10], 0
        mov     [xmb+12], bx
        mov     [xmb+14], dx
        jmp     xm_go
xm_put:                                         ; conventional DX:BX, length ECX -> ring offset EAX
        pushad
        add     ecx, 1
        and     ecx, 0FFFFFFFEh
        cmp     ecx, 2
        jae     .l
        mov     ecx, 2
.l:     mov     [xmb], ecx
        mov     [xmb+12], eax
        mov     ax, [xmsh]
        mov     [xmb+10], ax
        mov     word [xmb+4], 0
        mov     [xmb+6], bx
        mov     [xmb+8], dx
xm_go:  mov     si, xmb
        mov     ah, 0Bh
        call    far [xmsent]
        cmp     ax, 1
        jne     near die_io
        popad
        ret

; the bytes just read (DOS buffer, FGOT rounded up to 4) go into the movie ring: up to two runs + the mirror behind the ring end
xm_fill:
        movzx   ecx, word [fgot]
        add     ecx, 3
        and     ecx, 0FFFFFFFCh
        mov     [xf_n], ecx
        mov     ebx, [di+S_WOFF]
        mov     [xf_w], ebx
        mov     eax, [di+S_SIZE]
        sub     eax, ebx                        ; room before the ring end
        cmp     eax, ecx
        jb      .r1
        mov     eax, ecx
.r1:    mov     [xf_r1], eax
        mov     ecx, eax
        mov     eax, ebx
        mov     dx, [segld]
        xor     bx, bx
        call    xm_put
        mov     eax, [xf_w]
        mov     ecx, [xf_r1]
        xor     bx, bx
        call    xm_mirror
        mov     ecx, [xf_n]
        sub     ecx, [xf_r1]
        jbe     .x
        mov     dx, [segld]
        mov     bx, [xf_r1]
        xor     eax, eax
        push    ecx
        call    xm_put
        pop     ecx
        xor     eax, eax
        mov     bx, [xf_r1]
        call    xm_mirror
.x:     ret

xm_mirror:                                      ; ring bytes [EAX, EAX+ECX) that lie in the first [tail] bytes: write them behind the ring end too (source: DOS buffer at BX)
        mov     edx, [di+S_TAIL]
        sub     edx, eax
        jbe     .z
        cmp     edx, ecx
        jae     .k
        mov     ecx, edx
.k:     add     eax, [di+S_SIZE]
        mov     dx, [segld]
        call    xm_put
.z:     ret

; EAX = ring offset -> FS:ESI at the 6 bytes of a record header
rec_hdr:
        cmp     byte [v86], 0
        jne     .v
        mov     esi, [di+S_BASE]
        add     esi, eax
        ret
.v:     mov     ecx, 6
        mov     dx, ds
        mov     bx, hdrtmp
        call    xm_get
        mov     ax, ds
        mov     fs, ax
        mov     esi, hdrtmp
        ret

; EAX = ring offset, ECX = payload length -> FS:ESI at the payload (V86: fetched into the 64 KB record buffer)
rec_body:
        cmp     byte [v86], 0
        jne     .v
        mov     esi, [di+S_BASE]
        add     esi, eax
        ret
.v:     mov     dx, [segrec]
        xor     bx, bx
        call    xm_get
        mov     ax, [segrec]
        mov     fs, ax
        xor     esi, esi
        ret

; ============================================================================ XMS + unreal mode
xms_init:
        mov     ax, 4300h
        int     2Fh
        cmp     al, 80h
        je      .drv
        cmp     byte [v86], 0                   ; no HIMEM.SYS: the built-in handler (it needs real mode: EMM386/QEMM always bring an XMS driver)
        jne     near die_noxms
        mov     word [xmsent], xi_entry
        mov     [xmsent+2], cs
        mov     byte [xmsown], 1
        mov     byte [xmsok], 1
        call    xi_memsize
        cmp     dword [xi_free], 0
        je      near die_noext
        ret
.drv:   mov     ax, 4310h
        int     2Fh
        mov     [xmsent], bx
        mov     [xmsent+2], es
        push    cs
        pop     es
        mov     byte [xmsok], 1
        ret

xms_query:
        mov     ah, 8                           ; largest free block (KB)
        call far [xmsent]
        mov     [xmsfree], ax
        ret

xms_alloc:
        cmp     byte [a20on], 0
        jne     .a20ok
        mov     ah, 5                           ; A20 on (local), once
        call far [xmsent]
        cmp     ax, 1
        je      .a20ok
        cmp     byte [xmsown], 0
        jne     near die_a20
        jmp     near die_noxms
        mov     byte [a20on], 1
.a20ok: mov     ah, 9                           ; allocate
        mov     dx, [needkb]
        call far [xmsent]
        cmp     ax, 1
        jne     .refused
        mov     [xmsh], dx
        mov     ah, 0Ch                         ; lock -> DX:BX = linear address
        call far [xmsent]
        cmp     ax, 1
        jne     near die_mem
        shl     edx, 16
        mov     dx, bx
        mov     [xmsaddr], edx
        mov     byte [xmslock], 1
        clc
        ret
.refused:
        stc
        ret

; ============================================================================ built-in XMS (no HIMEM.SYS): A20 + extended memory
; The player only needs: A20 on/off (AH=5/6), the free size (AH=8), ONE block (AH=9 allocate, 0Ch lock, 0Dh unlock, 0Ah free). With no XMS driver this
; far-callable handler answers them: the block starts at 1 MB (linear 100000h) and is as big as the BIOS reports (INT 15h E801h / 88h, so a RAM disk
; that hooks INT 15h has already taken its share). The A20 line is switched on by port 92h, then the BIOS (INT 15h 2401h), then the keyboard
; controller, each time checked with the wrap-around test, and switched off again at exit if the player was the one who turned it on.
; (Anything else that uses extended memory without an XMS manager - there is nothing to arbitrate - would collide: do not run such a program together.)
xi_entry:
        push    ds
        push    cs
        pop     ds
        cmp     ah, 5
        je      .a20on
        cmp     ah, 6
        je      .a20off
        cmp     ah, 8
        je      .query
        cmp     ah, 9
        je      .alloc
        cmp     ah, 0Ah
        je      .free
        cmp     ah, 0Ch
        je      .lock
        cmp     ah, 0Dh
        je      .ok
        xor     ax, ax                          ; not implemented
        mov     bl, 80h
        jmp     .out
.ok:    mov     ax, 1
        jmp     .out
.query: mov     eax, [xi_free]
        cmp     eax, 65535
        jbe     .q1
        mov     eax, 65535
.q1:    mov     dx, ax
        jmp     .out
.alloc: movzx   edx, dx
        cmp     edx, [xi_free]
        ja      .nomem
        sub     [xi_free], edx
        mov     [xi_alloc], edx
        mov     dx, 1
        mov     ax, 1
        jmp     .out
.nomem: xor     ax, ax
        mov     bl, 0A0h
        jmp     .out
.free:  mov     eax, [xi_alloc]
        add     [xi_free], eax
        mov     dword [xi_alloc], 0
        mov     ax, 1
        jmp     .out
.lock:  mov     ax, 1
        mov     dx, 0010h                       ; linear 0010:0000 = 100000h
        xor     bx, bx
        jmp     .out
.a20on: call    xi_a20_on
        mov     ax, 1
        jnc     .out
        xor     ax, ax
        mov     bl, 82h
        jmp     .out
.a20off:call    xi_a20_off
        mov     ax, 1
.out:   pop     ds
        retf

xi_memsize:                                     ; [xi_free] = KB above 1 MB: INT 15h E801h (up to 4 GB), else 88h (up to 64 MB)
        mov     dword [xi_free], 0
        mov     ax, 0E801h
        int     15h
        jc      .old
        test    ax, ax
        jnz     .e1
        mov     ax, cx                          ; (some BIOSes answer in CX/DX)
        mov     bx, dx
.e1:    movzx   eax, ax
        movzx   ebx, bx
        shl     ebx, 6                          ; 64 KB blocks above 16 MB
        add     eax, ebx
        test    eax, eax
        jnz     .set
.old:   mov     ah, 88h
        int     15h
        jc      .none
        movzx   eax, ax
.set:   mov     [xi_free], eax
.none:  ret

xi_a20_test:                                    ; AX = 1 when the A20 line is on: 0000:0600 and FFFF:0610 are the same byte while A20 is off
        push    ds
        push    es
        cli                                     ; (the callers run with interrupts enabled)
        xor     ax, ax
        mov     es, ax
        mov     ax, 0FFFFh
        mov     ds, ax
        mov     al, [es:0600h]
        mov     ah, [ds:0610h]
        push    ax
        mov     byte [es:0600h], 00h
        mov     byte [ds:0610h], 0FFh
        cmp     byte [es:0600h], 0FFh           ; wrapped = A20 is off
        pop     ax
        mov     [ds:0610h], ah
        mov     [es:0600h], al
        mov     ax, 0
        je      .off
        mov     ax, 1
.off:   sti
        pop     es
        pop     ds
        ret

xi_a20_wait:                                    ; wait until the A20 line is on (up to a few ms): ZF clear = on
        mov     cx, 0FFFFh
.w:     call    xi_a20_test
        test    ax, ax
        jnz     .on
        loop    .w
        xor     ax, ax
        ret
.on:    or      ax, ax
        ret

xi_kb_wait:                                     ; keyboard controller: input buffer empty
        xor     cx, cx
.l:     in      al, 64h
        test    al, 2
        loopnz  .l
        ret

xi_a20_on:                                      ; CF clear = on
        call    xi_a20_test
        test    ax, ax
        jnz     .already
        in      al, 92h                         ; 1) fast A20: bit 1 of port 92h (bit 0 = system reset: keep it clear)
        cmp     al, 0FFh
        je      .bios
        or      al, 2
        and     al, 0FEh
        out     92h, al
        mov     byte [a20meth], 1
        call    xi_a20_wait
        jnz     .done
.bios:  mov     ax, 2401h                       ; 2) BIOS
        int     15h
        jc      .kbc
        test    ah, ah
        jnz     .kbc
        mov     byte [a20meth], 2
        call    xi_a20_wait
        jnz     .done
.kbc:   cli                                     ; 3) the keyboard controller: command D1h, then the output port with bit 1 set
        call    xi_kb_wait
        mov     al, 0D1h
        out     64h, al
        call    xi_kb_wait
        mov     al, 0DFh
        out     60h, al
        call    xi_kb_wait
        sti
        mov     byte [a20meth], 3
        call    xi_a20_wait
        jnz     .done
        mov     byte [a20meth], 0
        stc
        ret
.done:  mov     byte [a20mine], 1
        clc
        ret
.already:
        mov     byte [a20mine], 0               ; it was on before us: we do not own it, we will not switch it off
        mov     byte [a20meth], 0
        clc
        ret

xi_a20_off:
        cmp     byte [a20mine], 0
        je      .x
        mov     byte [a20mine], 0
        cmp     byte [a20meth], 1
        jne     .m2
        in      al, 92h
        and     al, 0FDh
        out     92h, al
        ret
.m2:    cmp     byte [a20meth], 2
        jne     .m3
        mov     ax, 2400h
        int     15h
        ret
.m3:    cli
        call    xi_kb_wait
        mov     al, 0D1h
        out     64h, al
        call    xi_kb_wait
        mov     al, 0DDh
        out     60h, al
        call    xi_kb_wait
        sti
.x:     ret

unreal_on:                                      ; FS and GS become flat 4 GB segments that survive in real mode
        mov     ax, cs
        movzx   eax, ax
        shl     eax, 4
        add     eax, gdt
        mov     [gdtr+2], eax
        cli
        lgdt    [gdtr]
        mov     eax, cr0
        or      al, 1
        mov     cr0, eax
        jmp     short .f1
.f1:    mov     bx, 8
        mov     fs, bx
        mov     gs, bx
        and     al, 0FEh
        mov     cr0, eax
        push    cs
        push    .f2
        retf
.f2:    xor     ax, ax
        mov     fs, ax                          ; real-mode load: base 0, the 4 GB limit stays
        mov     gs, ax
        sti
        ret

gdt:            dd 0, 0
                dd 0x0000FFFF, 0x00CF9200       ; selector 8: base 0, limit 4 GB (G=1), data, writable
gdtr:           dw 15
                dd 0

; ============================================================================ movie header
parse_movie:
        cmp     byte [v86], 0
        je      .fl
        xor     eax, eax                        ; V86: the header, palette and Huffman table (<= 2 KB) into the record buffer
        mov     ecx, 2048
        mov     dx, [segrec]
        xor     bx, bx
        call    xm_get
        mov     ax, [segrec]
        mov     fs, ax
.fl:    mov     esi, [mvbase]
        mov     eax, [fs:esi]
        cmp     eax, MAGICSMX1                  ; (the ring holds the decrypted movie; only the magic keeps the x)
        jne     .nx1
        mov     eax, MAGICSMV
        jmp     .nx2
.nx1:   cmp     eax, MAGICSMX2
        jne     .nx2
        mov     eax, MAGICSMV2
.nx2:   mov     dword [hdrlen], 16              ; SMV1: palette right behind the 16-byte header
        mov     word [tbllen], 0
        cmp     eax, MAGICSMV
        je      .hok
        cmp     eax, MAGICSMV2
        jne     near die_format
        movzx   ax, byte [fs:esi+16]            ; SMV2: u16 table length, then the palette, then the Huffman table
        mov     ah, [fs:esi+17]
        mov     [tbllen], ax
        mov     dword [hdrlen], 18
.hok:        movzx   ax, byte [fs:esi+8]
        mov     [bpp], al
        mov     ax, [fs:esi+4]
        mov     [vw], ax
        mov     ax, [fs:esi+6]
        mov     [vh], ax
        mov     al, [fs:esi+9]
        or      al, al
        jnz     .f
        mov     al, 30
.f:     movzx   ax, al
        mov     [fps], ax
        mov     eax, [fs:esi+10]
        mov     [nframes], eax
        mov     al, [bpp]
        cmp     al, 1
        je      .bok
        cmp     al, 2
        je      .bok
        cmp     al, 4
        je      .bok
        cmp     al, 8
        jne     near die_format
.bok:   cmp     word [vw], 320
        ja      near die_size
        cmp     word [vh], 200
        ja      near die_size
        cmp     word [vw], 1
        jb      near die_size
        cmp     word [vh], 1
        jb      near die_size
        ; derived values
        movzx   cx, byte [bpp]
        mov     ax, [vw]
        mul     cx
        add     ax, 7
        shr     ax, 3
        mov     [rowbytes], ax                  ; bytes per picture row
        mov     al, 8
        xor     ah, ah
        div     byte [bpp]
        mov     [ppb], al                       ; pixels per byte
        mov     cl, [bpp]
        mov     al, 1
        shl     al, cl
        dec     al
        mov     [pmask], al                     ; pixel value mask (255 at 8 bit: 1<<8 wraps to 0, minus 1 = 255)
        mov     ax, 320
        sub     ax, [vw]
        shr     ax, 1
        mov     [xoff], ax
        mov     ax, 200
        sub     ax, [vh]
        shr     ax, 1
        mov     [yoff], ax
        movzx   eax, word [yoff]
        imul    eax, 320
        movzx   edx, word [xoff]
        add     eax, edx
        add     eax, [vlin]
        mov     [vbase], eax                    ; linear address of the picture's top left pixel
        movzx   eax, byte [bpp]                 ; first frame record = header + palette
        mov     ecx, 1
        mov     cl, [bpp]
        mov     edx, 1
        shl     edx, cl
        imul    edx, 3
        add     edx, 16
        mov     eax, [hdrlen]
        sub     edx, 16
        add     edx, eax                        ; (edx was 16 + palette)
        movzx   eax, word [tbllen]
        add     edx, eax
        mov     [mvfirst], edx                  ; ring offset of the first frame record
        mov     eax, [mvbase]
        add     eax, [hdrlen]
        mov     [palptr], eax                   ; the palette
        cmp     word [tbllen], 0
        je      .nt
        movzx   ecx, word [tbllen]
        mov     esi, [mvbase]
        add     esi, [mvfirst]
        sub     esi, ecx
        call    hf_init
.nt:    ret

; ============================================================================ video
video_on:
        call    xt_build
        cmp     byte [v86], 0
        je      .nfs
        mov     ax, [segrec]                    ; V86: the palette sits in the record buffer (the header was fetched there)
        mov     fs, ax
.nfs:
        mov     ax, 13h
        int     10h
        mov     byte [vhw], 1
        mov     esi, [palptr]                   ; palette: (1<<bpp) RGB triplets, 8 bit -> 6 bit DAC
        movzx   cx, byte [bpp]
        mov     bx, 1
        shl     bx, cl
        xor     di, di
.pl:    mov     dx, 3C8h
        mov     ax, di
        out     dx, al
        inc     dx
        mov     al, [fs:esi]
        shr     al, 2
        out     dx, al
        mov     al, [fs:esi+1]
        shr     al, 2
        out     dx, al
        mov     al, [fs:esi+2]
        shr     al, 2
        out     dx, al
        add     esi, 3
        inc     di
        cmp     di, bx
        jb      .pl
        ret

; ============================================================================ frame decoding
; one frame record at [fptr]: u8 type (0 key raw, 1 key lzss, 2 diff raw, 3 diff lzss), u16 payload length, u16 raw length
prep_frame:                                     ; the next record of the movie stream: read + decompress into the raw buffer
        mov     di, st_mov
        mov     ecx, 5
        call    st_need                         ; header present?
        jc      near prep_eof
        mov     eax, [di+S_ROFF]
        call    rec_hdr
        mov     al, [fs:esi]
        mov     [ftype], al
        movzx   ecx, word [fs:esi+1]            ; payload length
        mov     ax, [fs:esi+3]
        mov     [rlen], ax
        add     ecx, 5
        mov     [reclen], ecx
        call    st_need                         ; the whole record present? (blocks on the disk only if the ring ran dry)
        jc      near prep_eof
        mov     eax, [di+S_ROFF]                ; payload (the mirror behind the ring makes a wrapped record contiguous)
        add     eax, 5
        mov     ecx, [reclen]
        sub     ecx, 5
        call    rec_body
        mov     ax, [psseg]
        mov     es, ax
        test    byte [ftype], 4
        jnz     .hf
        test    byte [ftype], 1
        jnz     .lz
        movzx   ecx, word [rlen]                ; raw: copy to the buffer
        add     ecx, 3
        shr     ecx, 2
        jz      .apply                          ; (an empty record: a LOOP with CX = 0 would copy 64K dwords)
        xor     di, di
.cp:    mov     eax, [fs:esi]
        mov     [es:di], eax
        add     esi, 4
        add     di, 4
        loop    .cp
        jmp     .apply
.lz:    call    lz_dec
        jc      near die_corrupt
        jmp     .apply
.hf:    call    hf_dec
        jc      near die_corrupt
.apply: push    cs
        pop     es
        mov     di, st_mov
        mov     ecx, [reclen]
        call    st_eat
        clc
        ret

; put the prepared record on the screen: wait for the vertical retrace, then write (key: whole picture, diff: the changed bytes)
show_frame:
        cmp     dword [qn], 0
        je      near .x
        call    vsync
        cmp     byte [v86], 0
        je      .nfv
        mov     ax, 0A000h                      ; V86: FS = the VGA window
        mov     fs, ax
.nfv:   mov     bx, [qhead]
        add     bx, bx
        mov     ax, [qseg+bx]
        mov     es, ax
        mov     ax, [qtyp+bx]
        mov     [ftype], al
        mov     ax, [qrl+bx]
        mov     [rlen], ax
        test    byte [ftype], 2
        jnz     .diff
        cmp     byte [fastok], 0
        je      .kslow
        call    key_fast
        jmp     .kd
.kslow: call    pos_reset
        xor     si, si
.k:     mov     ax, [cury]
        cmp     ax, [vh]
        jae     .kd
        mov     al, [es:si]
        inc     si
        call    emit_byte
        jmp     .k
.diff:  call    apply_diff
.kd:    push    cs
        pop     es
        mov     ax, [qhead]                     ; the slot is free again
        inc     ax
        cmp     ax, [qs]
        jb      .h
        xor     ax, ax
.h:     mov     [qhead], ax
        dec     dword [qn]
.x:     ret

; decode the next record into the slot behind the queue ([pinl] = 1 when it is on the critical path); CF = none
prep_one:
        mov     eax, [mstick]
        mov     [tp0], eax
        mov     ax, [qhead]
        add     ax, [qn]
        cmp     ax, [qs]
        jb      .s
        sub     ax, [qs]
.s:     mov     [pslot], ax
        mov     bx, ax
        add     bx, bx
        mov     ax, [qseg+bx]
        mov     [psseg], ax
        call    prep_frame
        jc      near .eof
        mov     bx, [pslot]
        add     bx, bx
        movzx   ax, byte [ftype]
        mov     [qtyp+bx], ax
        mov     ax, [rlen]
        mov     [qrl+bx], ax
        mov     eax, [mstick]
        sub     eax, [tp0]
        cmp     eax, 4000
        jbe     .m
        mov     eax, 4000
.m:     mov     [qms+bx], ax
        movzx   ax, byte [pinl]
        mov     [qinl+bx], ax
        movzx   ecx, word [rlen]                ; decode-speed estimate: ms per KB (x256), slowly decaying maximum
        cmp     ecx, 2048
        jb      .nr
        movzx   eax, word [qms+bx]
        shl     eax, 18
        xor     edx, edx
        div     ecx
        mov     edx, [decrate]
        mov     ecx, edx
        shr     ecx, 4
        sub     edx, ecx
        cmp     eax, edx
        jae     .u
        mov     eax, edx
.u:     mov     [decrate], eax
.nr:    inc     dword [qn]
        clc
        ret
.eof:   stc
        ret

; idle time: decode one more record ahead when its whole record is already in the ring (never waits for the disk), the predicted
; decode time (with 25 % margin) fits before the due time, and the ring is not running low
ahead_step:                                     ; slack = time left before the next frame is due
        mov     eax, [due]
        sub     eax, [mstick]
        mov     [aslack], eax
        call    ahead_core
        ret

; [aslack] = ms available. CF clear = one record was decoded, CF set = nothing done
ahead_core:
        movzx   eax, word [qs]
        cmp     [qn], eax
        jae     near .no
        mov     eax, [fr]
        add     eax, [qn]
        cmp     eax, [nframes]
        jae     near .no
        mov     di, st_mov
        mov     ecx, [di+S_WR]
        sub     ecx, [di+S_RD]
        cmp     ecx, 5
        jb      near .no
        push    ecx
        mov     eax, [di+S_ROFF]
        call    rec_hdr
        pop     ecx
        movzx   eax, word [fs:esi+1]
        add     eax, 5
        cmp     ecx, eax
        jb      near .no
        mov     edx, [di+S_SIZE]
        shr     edx, 1
        cmp     ecx, edx
        jae     .ok
        cmp     byte [di+S_EOF], 0
        je      near .no                        ; below half a ring and more to read: leave the time to the disk
.ok:    movzx   eax, word [fs:esi+3]
        imul    eax, [decrate]
        shr     eax, 18
        inc     eax
        mov     edx, eax
        shr     edx, 2
        add     eax, edx
        mov     edx, [aslack]
        test    edx, edx
        jle     near .no
        cmp     edx, eax
        jbe     near .no
        mov     byte [pinl], 0
        call    prep_one
        jc      .eof
        inc     dword [aheadn]
        clc
        ret
.eof:   mov     eax, [fr]                       ; the movie is shorter than its header says
        add     eax, [qn]
        mov     [nframes], eax
.no:    stc
        ret

; wait for the START of a vertical retrace (the beam is at the top: the picture is rewritten ahead of it, no tearing); gives up after 25 ms
vsync:
        mov     eax, [mstick]
        push    eax
        call    vsync_w
        pop     eax
        mov     ebx, [mstick]
        sub     ebx, eax
        add     [vsw], ebx                      ; time spent waiting for the retrace (not work)
        ret

; wait for the START of a vertical retrace. Once the retrace period is known ([vsper], measured at start) the wait is PRODUCTIVE: while the
; expected wait is long enough, one more record is decoded ahead or one disk read is made. Gives up after 25 ms.
vsync_w:
        cmp     byte [skipthis], 0
        jne     .r
        cmp     byte [nosync], 0
        jne     .r
        cmp     byte [freerun], 0
        jne     .r
        mov     ebx, [mstick]
        add     ebx, 25
        mov     [vsdl], ebx
        mov     dx, 3DAh
.l1:    in      al, dx
        test    al, 8
        jz      .l2                             ; not in a retrace: wait for the next one
        mov     eax, [mstick]
        cmp     eax, [vsdl]
        jb      .l1
        ret
.l2:    in      al, dx
        test    al, 8
        jnz     .got
        mov     eax, [mstick]
        cmp     eax, [vsdl]
        jae     .r
        cmp     dword [vsper], 0
        je      .l2
        call    vs_work
        mov     dx, 3DAh
        jmp     .l2
.got:   mov     eax, [mstick]
        mov     [vsref], eax                    ; keeps the phase of the retrace clock
.r:     ret

; ms left until the next retrace -> decode ahead or read, when it fits
vs_work:
        mov     eax, [mstick]
        sub     eax, [vsref]
        shl     eax, 4
        xor     edx, edx
        div     dword [vsper]                   ; EDX = 1/16 ms since the last (predicted) retrace start
        mov     eax, [vsper]
        sub     eax, edx
        shr     eax, 4
        dec     eax                             ; (the clock ticks in whole ms)
        jle     .no
        mov     [aslack], eax
        mov     [vslack], eax
        call    audio_service
        call    ahead_core
        jc      .rd
        inc     dword [vswork]
        ret
.rd:    mov     eax, [vslack]
        call    bg_fit                          ; nothing to decode: one disk read that fits
.no:    ret

; measure the retrace period: 8 retraces (about 115 ms); [vsper] in 1/16 ms, 0 = unknown (then the wait is a plain spin)
vs_calibrate:
        mov     dword [vsper], 0
        cmp     byte [nosync], 0
        jne     .x
        cmp     byte [freerun], 0
        jne     .x
        mov     eax, [mstick]
        add     eax, 400
        mov     [vsdl], eax
        call    vs_edge
        jc      .x
        mov     [vst0], eax
        mov     [vsref], eax
        mov     cx, 8
.l:     push    cx
        call    vs_edge
        pop     cx
        jc      .x
        loop    .l
        mov     [vsref], eax
        sub     eax, [vst0]
        shl     eax, 4
        xor     edx, edx
        mov     ecx, 8
        div     ecx
        cmp     eax, 5*16
        jb      .x
        cmp     eax, 40*16
        ja      .x
        mov     [vsper], eax
.x:     ret

vs_edge:                                        ; EAX = [mstick] at the start of the next retrace; CF = timeout ([vsdl])
        mov     dx, 3DAh
.a:     in      al, dx
        test    al, 8
        jz      .b
        mov     eax, [mstick]
        cmp     eax, [vsdl]
        jb      .a
        stc
        ret
.b:     in      al, dx
        test    al, 8
        jnz     .c
        mov     eax, [mstick]
        cmp     eax, [vsdl]
        jb      .b
        stc
        ret
.c:     mov     eax, [mstick]
        clc
        ret


prep_eof:                                       ; the file ended early: CF = nothing decoded
        stc
        ret

; LZSS: payload at FS:ESI, output ES:0, [rlen] bytes. CF set on error.
lz_dec:
        mov     bx, [rlen]
        xor     di, di
.top:   cmp     di, bx
        jae     near .ok
        mov     dl, [fs:esi]
        inc     esi
        mov     dh, 8
.bit:   cmp     di, bx
        jae     near .ok
        shr     dl, 1
        jnc     .match
        mov     al, [fs:esi]
        inc     esi
        mov     [es:di], al
        inc     di
        dec     dh
        jnz     .bit
        jmp     .top
.match: mov     al, [fs:esi]
        mov     ah, [fs:esi+1]
        add     esi, 2
        mov     cl, ah
        and     cl, 15
        add     cl, 3
        xor     ch, ch                          ; length 3..18
        shr     ah, 4                           ; offset = al | (ah << 8)
        or      ax, ax
        jz      near .bad
        mov     bp, di
        sub     bp, ax
        jb      near .bad
        mov     ax, di
        add     ax, cx
        jc      near .bad
        cmp     ax, bx
        ja      near .bad
.c:     mov     al, [es:bp]
        mov     [es:di], al
        inc     bp
        inc     di
        loop    .c
        dec     dh
        jnz     .bit
        jmp     .top
.ok:    clc
        ret
.bad:   stc
        ret

; ---- LZHUFF (S2-like): canonical Huffman over LZSS tokens, ONE code table for the movie (SMV2 header) ----
; bit reader state: FS:ESI byte pointer, dl = current byte, dh = bits left
; bit reader of the Huffman decoder: EDX = bit accumulator (next bit = bit 31), CH = number of valid bits, FS:ESI = next payload byte
hrefill:
.l:     cmp     ch, 24
        ja      .ok
        movzx   eax, byte [fs:esi]
        inc     esi
        mov     cl, 24
        sub     cl, ch
        shl     eax, cl
        or      edx, eax
        add     ch, 8
        jmp     .l
.ok:    ret

; one symbol: BP -> table descriptor (lut, cnt, fc, fo, sym words); returns AX = symbol, CF set on a bad code
hsymdec:
        call    hrefill
        mov     ebx, edx
        shr     ebx, 20                         ; the next 12 bits index the table
        add     bx, bx
        add     bx, [bp]
        mov     ax, [bx]
        test    ax, ax
        jz      .slow
        mov     cl, ah
        shr     cl, 2                           ; code length
        and     ax, 3FFh
        shl     edx, cl
        sub     ch, cl
        clc
        ret
.slow:  push    esi                             ; codes of 13..15 bits: canonical compare
        push    edi
        mov     word [slq], 13
.sl:    mov     cl, 32
        sub     cl, [slq]
        mov     ebx, edx
        shr     ebx, cl                         ; the first l bits
        mov     si, [slq]
        add     si, si
        mov     di, [bp+4]
        add     di, si
        mov     ax, bx
        sub     ax, [di]                     ; code - first code of this length
        jb      .nx
        mov     di, [bp+2]
        add     di, si
        cmp     ax, [di]
        jae     .nx
        mov     di, [bp+6]
        add     di, si
        add     ax, [di]
        add     ax, ax
        mov     di, [bp+8]
        add     di, ax
        mov     ax, [di]
        mov     cl, [slq]
        shl     edx, cl
        sub     ch, cl
        clc
        jmp     .sd
.nx:    inc     word [slq]
        cmp     word [slq], 16
        jb      .sl
        stc
.sd:    pop     edi
        pop     esi
        ret

; build canonical tables: SI -> lengths (bytes), CX = n, DI -> count[16] words, BX -> symbol words
canon_build:
        mov     [hsym], bx
        push    di
        push    cx
        mov     cx, 16
        xor     ax, ax
.z:     mov     [di], ax
        add     di, 2
        loop    .z
        pop     cx
        pop     di
        push    si
        push    cx
.c1:    movzx   bx, byte [si]
        shl     bx, 1
        inc     word [di+bx]
        inc     si
        loop    .c1
        pop     cx
        pop     si
        ; offsets[l+1] = offsets[l] + count[l]
        mov     word [coffs+2], 0
        mov     bx, 1
.o:     mov     ax, bx
        shl     ax, 1
        mov     bp, ax
        mov     ax, [coffs+bp]
        add     ax, [di+bp]
        mov     [coffs+bp+2], ax
        inc     bx
        cmp     bx, 16
        jb near .o
        ; symbol[offsets[len[i]]++] = i
        xor     dx, dx                          ; i
.s:     cmp     dx, cx
        jae near .sd
        movzx   bx, byte [si]
        or      bx, bx
        jz near .sn
        shl     bx, 1
        mov     ax, [coffs+bx]
        inc     word [coffs+bx]
        shl     ax, 1
        mov     bp, [hsym]
        add     bp, ax
        mov     [bp], dx
.sn:    inc     si
        inc     dx
        jmp     .s
.sd:    ret


hf_init:                                        ; ESI = linear address of the 273-byte table (519 symbol + 26 bucket lengths, 4 bits each)
        xor     bx, bx
.nl:    mov     ax, bx
        shr     ax, 1
        movzx   edx, ax
        mov     al, [fs:esi+edx]
        test    bl, 1
        jz      .lo
        shr     al, 4
        jmp     .st
.lo:    and     al, 15
.st:    cmp     bx, 519
        jae     .off
        mov     [slen+bx], al
        jmp     .nx
.off:   mov     di, bx
        sub     di, 519
        mov     [olen+di], al
.nx:    inc     bx
        cmp     bx, 545
        jb      .nl
        mov     si, slen
        mov     cx, 519
        mov     di, scnt
        mov     bx, ssym
        call    canon_build
        mov     si, olen
        mov     cx, 26
        mov     di, ocnt
        mov     bx, osym
        call    canon_build
        mov     bp, sdesc
        call    lut_build
        mov     bp, odesc
        call    lut_build
        ret

; BP -> descriptor: fill the 12-bit lookup table (entry = length<<10 | symbol, 0 = longer code) and the first-code / first-index arrays
lut_build:
        mov     di, [bp]
        mov     cx, 4096
        xor     ax, ax
.z:     mov     [di], ax
        add     di, 2
        loop    .z
        mov     word [lfirst], 0
        mov     word [loff], 0
        mov     word [llen], 1
.len:   mov     bx, [llen]
        add     bx, bx
        mov     si, [bp+2]
        mov     cx, [si+bx]                     ; number of codes of this length
        mov     si, [bp+4]
        mov     ax, [lfirst]
        mov     [si+bx], ax
        mov     si, [bp+6]
        mov     ax, [loff]
        mov     [si+bx], ax
        cmp     word [llen], 12
        ja      .next
        xor     dx, dx
.k:     cmp     dx, cx
        jae     .next
        mov     ax, [loff]
        add     ax, dx
        add     ax, ax
        mov     si, [bp+8]
        add     si, ax
        mov     ax, [si]                        ; symbol
        mov     di, [llen]
        shl     di, 10
        or      ax, di
        mov     [lent], ax
        push    cx
        mov     cx, 12
        sub     cx, [llen]                      ; CL = 12 - length
        mov     ax, [lfirst]
        add     ax, dx                          ; the code
        mov     di, ax
        shl     di, cl
        mov     ax, 1
        shl     ax, cl
        mov     cx, ax                          ; number of table entries for this code
        add     di, di
        add     di, [bp]
        mov     ax, [lent]
.f:     mov     [di], ax
        add     di, 2
        loop    .f
        pop     cx
        inc     dx
        jmp     .k
.next:  mov     ax, [lfirst]
        add     ax, cx
        add     ax, ax
        mov     [lfirst], ax
        add     [loff], cx
        inc     word [llen]
        cmp     word [llen], 16
        jb      .len
        ret

; payload at FS:ESI, output ES:0, [rlen] bytes. CF set on error.
hf_dec:
        xor     edx, edx
        xor     cx, cx                          ; no bits yet
        xor     di, di
.loop:  cmp     di, [rlen]
        jae     near .ok
        mov     bp, sdesc
        call    hsymdec
        jc      near .bad
        cmp     ax, 256
        jae     .len
        mov     [es:di], al
        inc     di
        jmp     .loop
.len:   sub     ax, 253                         ; match length 3..265
        mov     [hlen], ax
        mov     bp, odesc
        call    hsymdec
        jc      near .bad
        movzx   bx, al
        mov     [hbk], bx
        call    hrefill
        mov     bx, [hbk]
        mov     al, [obits+bx]                  ; number of extra bits (at most 11)
        xor     ebp, ebp
        test    al, al
        jz      .noex
        mov     bl, al
        mov     cl, 32
        sub     cl, bl
        mov     ebp, edx
        shr     ebp, cl
        mov     cl, bl
        shl     edx, cl
        sub     ch, cl
.noex:  mov     bx, [hbk]
        add     bx, bx
        mov     ax, [obase+bx]
        add     ax, bp                          ; offset
        or      ax, ax
        jz      near .bad
        mov     bx, di
        sub     bx, ax
        jb      near .bad
        mov     ax, [hlen]
        add     ax, di
        jc      near .bad
        cmp     ax, [rlen]
        ja      near .bad
        mov     [bcnt], ch
        mov     cx, [hlen]
        mov     ax, es
        push    ds
        mov     ds, ax                          ; DS = ES: forward byte copy inside the raw buffer (overlap = repeat, as LZ needs)
        push    esi
        mov     si, bx
        rep     movsb
        pop     esi
        pop     ds
        mov     ch, [bcnt]
        jmp     .loop
.ok:    clc
        ret
.bad:   stc
        ret

; screen position state for emit_byte: [xb] byte column, [cury] row, [curx] pixel column, [vptr] linear address
pos_reset:
        mov     word [xb], 0
        mov     word [cury], 0
        mov     word [curx], 0
        mov     eax, [vbase]
        mov     [vptr], eax
        ret

pos_set:                                        ; EAX = byte index inside the picture -> xb, cury, curx, vptr
        xor     edx, edx
        movzx   ecx, word [rowbytes]
        div     ecx
        mov     [cury], ax
        mov     [xb], dx
        mov     ax, dx
        movzx   cx, byte [ppb]
        mul     cx
        mov     [curx], ax
        movzx   eax, word [cury]
        imul    eax, 320
        add     eax, [vbase]
        movzx   edx, word [curx]
        add     eax, edx
        mov     [vptr], eax
        ret

; ---- fast path (the picture width is a multiple of pixels-per-byte): one table lookup + one wide write per packed byte
xt_build:                                       ; xt[v*8 + k] = pixel k (high bits first) of the packed byte v
        xor     bx, bx
.v:     mov     di, bx
        shl     di, 3
        add     di, xt
        mov     dl, [ppb]
        mov     cl, 8
.k:     sub     cl, [bpp]
        mov     al, bl
        shr     al, cl
        and     al, [pmask]
        mov     [di], al
        inc     di
        dec     dl
        jnz     .k
        inc     bx
        cmp     bx, 256
        jb      .v
        mov     byte [fastok], 0
        mov     ax, [vw]
        xor     dx, dx
        movzx   cx, byte [ppb]
        div     cx
        test    dx, dx
        jnz     .no
        mov     byte [fastok], 1
.no:    ret

; ECX packed bytes from ES:SI to FS:EDI (advances both)
fastcopy:
        cmp     byte [ppb], 1
        je      near fl1
        cmp     byte [ppb], 2
        je      near fl2
        cmp     byte [ppb], 4
        je      near fl4
        jmp     near fl8
fl1:    mov     eax, ecx
        shr     ecx, 2
        jz      .t
.d:     mov     ebx, [es:si]
        mov     [fs:edi], ebx
        add     si, 4
        add     edi, 4
        dec     ecx
        jnz     .d
.t:     and     eax, 3
        jz      .e
        mov     ecx, eax
.b:     mov     al, [es:si]
        mov     [fs:edi], al
        inc     si
        inc     edi
        dec     ecx
        jnz     .b
.e:     ret
fl2:    movzx   ebx, byte [es:si]
        inc     si
        mov     ax, [xt+ebx*8]
        mov     [fs:edi], ax
        add     edi, 2
        dec     ecx
        jnz     fl2
        ret
fl4:    movzx   ebx, byte [es:si]
        inc     si
        mov     eax, [xt+ebx*8]
        mov     [fs:edi], eax
        add     edi, 4
        dec     ecx
        jnz     fl4
        ret
fl8:    movzx   ebx, byte [es:si]
        inc     si
        mov     eax, [xt+ebx*8]
        mov     edx, [xt+ebx*8+4]
        mov     [fs:edi], eax
        mov     [fs:edi+4], edx
        add     edi, 8
        dec     ecx
        jnz     fl8
        ret

key_fast:                                       ; the raw buffer holds the whole picture
        xor     si, si
        movzx   eax, word [rowbytes]
        movzx   edx, word [vh]
        imul    eax, edx
        movzx   edx, word [rlen]
        cmp     edx, eax
        jb      near die_corrupt
        mov     word [frow], 0
.r:     mov     ax, [frow]
        cmp     ax, [vh]
        jae     .d
        movzx   eax, word [frow]
        imul    eax, 320
        add     eax, [vbase]
        mov     edi, eax
        movzx   ecx, word [rowbytes]
        call    fastcopy
        inc     word [frow]
        jmp     .r
.d:     ret

apply_fast:                                     ; [skip][count][count bytes] ... (varints), written a row segment at a time
        xor     si, si
        mov     dword [dpos], 0
.rec:   cmp     si, [rlen]
        jae     near .done
        call    rd_var
        add     [dpos], eax
        call    rd_var
        mov     [dn], eax
        mov     eax, [dpos]
        xor     edx, edx
        movzx   ecx, word [rowbytes]
        div     ecx
        cmp     eax, 0FFFFh
        ja      near die_corrupt
        mov     [frow], ax
        mov     [fxb], dx
        mov     eax, [dn]
        add     [dpos], eax
.seg:   mov     ecx, [dn]
        test    ecx, ecx
        jz      near .rec
        mov     ax, [frow]
        cmp     ax, [vh]
        jae     near die_corrupt
        movzx   eax, word [rowbytes]
        movzx   edx, word [fxb]
        sub     eax, edx                        ; bytes left in this row
        cmp     ecx, eax
        jbe     .n
        mov     ecx, eax
.n:     sub     [dn], ecx
        movzx   eax, si
        add     eax, ecx
        movzx   edx, word [rlen]
        cmp     eax, edx
        ja      near die_corrupt
        movzx   eax, word [frow]
        imul    eax, 320
        add     eax, [vbase]
        movzx   edx, word [fxb]
        movzx   ebx, byte [ppb]
        imul    edx, ebx
        add     eax, edx
        mov     edi, eax
        call    fastcopy
        mov     word [fxb], 0
        inc     word [frow]
        jmp     .seg
.done:  ret

; AL = one packed byte (ppb pixels, high bits first) -> VGA window; advances to the next byte
emit_byte:
        mov     edi, [vptr]
        mov     ah, al
        mov     dl, [ppb]
        mov     cl, 8
        mov     bx, [curx]
.px:    sub     cl, [bpp]
        mov     al, ah
        shr     al, cl
        and     al, [pmask]
        cmp     bx, [vw]
        jae     .skip                           ; padding pixel beyond the picture width
        mov     [fs:edi], al
.skip:  inc     edi
        inc     bx
        dec     dl
        jnz     .px
        movzx   eax, byte [ppb]
        add     [vptr], eax
        mov     [curx], bx
        inc     word [xb]
        mov     ax, [xb]
        cmp     ax, [rowbytes]
        jb      .done
        mov     word [xb], 0                    ; next picture row
        mov     word [curx], 0
        inc     word [cury]
        movzx   eax, word [cury]
        imul    eax, 320
        add     eax, [vbase]
        mov     [vptr], eax
.done:  ret

rd_var:                                         ; varint at ES:SI -> EAX
        xor     eax, eax
        xor     cl, cl
.l:     movzx   edx, byte [es:si]
        inc     si
        mov     bl, dl
        and     edx, 7Fh
        shl     edx, cl
        or      eax, edx
        add     cl, 7
        test    bl, 80h
        jnz     .l
        ret

apply_diff:                                     ; [skip][count][count bytes] ... until the raw data ends
        cmp     byte [fastok], 0
        je      .slow
        jmp     near apply_fast
.slow:  xor     si, si
        mov     dword [dpos], 0
.rec:   cmp     si, [rlen]
        jae     .done
        call    rd_var
        add     [dpos], eax
        call    rd_var
        mov     [dn], eax
        mov     eax, [dpos]
        push    si
        call    pos_set
        pop     si
        mov     ax, [cury]
        cmp     ax, [vh]
        jae     near die_corrupt
.b:     cmp     dword [dn], 0
        je      .next
        mov     ax, [cury]
        cmp     ax, [vh]
        jae     near die_corrupt
        mov     al, [es:si]
        inc     si
        call    emit_byte
        dec     dword [dn]
        inc     dword [dpos]
        jmp     .b
.next:  jmp     .rec
.done:  ret

; ============================================================================ timing (millisecond clock)
; plain: IRQ0 at ~1000 Hz.  With sound the sound interrupt keeps the same clock (see irq0a).
timer_on:
        mov     ax, 3508h
        int     21h
        mov     [oldvec], bx
        mov     [oldvec+2], es
        push    cs
        pop     es
        mov     dword [mstick], 0
        mov     word [acc], 0
        cli
        mov     dx, irq0t
        mov     ax, 2508h
        int     21h
        mov     al, 34h
        out     43h, al
        mov     al, 1193 & 255
        out     40h, al
        mov     al, 1193 >> 8
        out     40h, al
        sti
        mov     byte [thw], 1
        ret

irq0t:
        push    ax
        inc     dword [cs:mstick]
        mov     ax, [cs:acc]
        add     ax, 1193
        mov     [cs:acc], ax
        jc near .chain
        mov     al, 20h
        out     20h, al
        pop     ax
        iret
.chain: pop     ax
        jmp     far [cs:oldvec]

shutdown:                                       ; restore timer / speaker / text mode / extended memory (safe to call twice)
        cmp     byte [thw], 0
        je      .a
        cli
        mov     al, 36h
        out     43h, al
        xor     al, al
        out     40h, al
        out     40h, al
        push    ds
        lds     dx, [cs:oldvec]
        mov     ax, 2508h
        int     21h
        pop     ds
        sti
        mov     byte [thw], 0
.a:     cmp     byte [ahw], 0
        je      .b
        cli
        in      al, 61h
        and     al, 0FCh
        out     61h, al
        mov     al, 36h
        out     43h, al
        xor     al, al
        out     40h, al
        out     40h, al
        push    ds
        lds     dx, [cs:oldvec]
        mov     ax, 2508h
        int     21h
        pop     ds
        sti
        mov     byte [ahw], 0
.b:     cmp     byte [vhw], 0
        je      .c
        mov     ax, 3
        int     10h
        mov     byte [vhw], 0
.c:     cmp     byte [xmslock], 0
        je      .d
        mov     ah, 0Dh                         ; unlock + free the XMS block
        mov     dx, [xmsh]
        call far [xmsent]
        mov     ah, 0Ah
        mov     dx, [xmsh]
        call far [xmsent]
        mov     byte [xmslock], 0
.d:     cmp     byte [a20on], 0
        je      .e
        mov     ah, 6                           ; A20 off again (local)
        call far [xmsent]
        mov     byte [a20on], 0
.e:     ret

; ============================================================================ sound
audio_open:                                     ; the SPK file is in extended memory at [spkbase]
        cmp     byte [v86], 0
        je      .nfs
        mov     ax, [segspkv]
        mov     fs, ax
.nfs:   mov     esi, [spkbase]
        cmp     dword [fs:esi], MAGICSPK
        jne     near die_spk
        mov     ax, [fs:esi+4]
        mov     [arate], ax
        mov     al, [fs:esi+6]
        mov     [abits], al
        cmp     al, 4
        je      .b
        cmp     al, 2
        jne     near die_spk
.b:     mov     eax, [fs:esi+8]
        mov     [atotal], eax
        cmp     word [arate], 1000
        jb      near die_spk
        cmp     word [arate], 22050
        ja      near die_spk
        mov     word [ak], 1                    ; K = smallest with rate * K >= 13000
.k:     movzx   eax, word [arate]
        movzx   edx, word [ak]
        imul    eax, edx
        cmp     eax, 13000
        jae     .kd
        inc     word [ak]
        jmp     .k
.kd:    mov     ebx, eax
        shr     eax, 1
        add     eax, 1193182
        xor     edx, edx
        div     ebx
        mov     [apit], ax
        movzx   ebx, ax
        mov     eax, 1193182
        xor     edx, edx
        div     ebx
        mov     [tickhz], ax
        xor     si, si
.xl:    movzx   eax, si
        movzx   edx, word [apit]
        sub     edx, 4
        imul    eax, edx
        xor     edx, edx
        mov     ebx, 255
        div     ebx
        add     al, 2
        mov     [xlattab+si], al
        inc     si
        cmp     si, 256
        jb      .xl
        mov     byte [aon], 1
        ret

audio_rewind:                                   ; start of the track; the interrupt must not consume meanwhile
        mov     byte [apaused], 1
        mov     di, st_snd
        mov     eax, 16                         ; the data starts behind the 16-byte header
        call    st_restart
        mov     eax, [atotal]
        mov     [aleft], eax
        mov     dword [apred], 0
        mov     byte [aidx], 0
        mov     dword [aprev], 0
        mov     byte [accnt], 0
        mov     word [aplay], 0
        mov     word [afill], 0
        movzx   ax, byte [xlattab+128]
        mov     [acur], al
.pf:    call    audio_service                   ; prefill the ring completely before the first frame is drawn
        mov     ax, [afill]
        sub     ax, [aplay]
        cmp     ax, RINGHI
        jb      near .pf
        mov     byte [apaused], 0
        ret

audio_service:                                  ; keep the ring about 3/4 full, bounded work per call
        cmp     byte [aon], 0
        je near .r
        mov     word [asvc], 200
.l:     mov     ax, [afill]
        sub     ax, [aplay]
        cmp     ax, RINGHI
        jae near .r
        call    a_one_sample
        dec     word [asvc]
        jnz near .l
.r:     ret

; next ADPCM code -> AL, CF set at the end of the data. The SPK stream sits in its extended-memory ring (FS is flat).
a_next_code:
        cmp     byte [accnt], 0
        jne     near .have
        mov     di, st_snd
        mov     eax, [di+S_WR]
        cmp     eax, [di+S_RD]
        ja      .ok
        cmp     byte [di+S_EOF], 0              ; nothing buffered: the end of the file, or the disk is behind
        jne     near .eof
        call    st_fill
        jc      near .eof
        mov     eax, [di+S_WR]
        cmp     eax, [di+S_RD]
        jbe     near .eof
.ok:    cmp     byte [v86], 0
        je      .nfs
        mov     ax, [segspkv]
        mov     fs, ax
.nfs:   mov     esi, [di+S_BASE]
        add     esi, [di+S_ROFF]
        mov     al, [fs:esi]
        mov     [acbyte], al
        mov     ecx, 1
        call    st_eat
        mov     al, 8
        mov     cl, [abits]
        xor     ah, ah
        div     cl
        mov     [accnt], al
.have:  mov     cl, [abits]
        mov     al, [acbyte]
        mov     ah, 1
        shl     ah, cl
        dec     ah
        and     al, ah                          ; code
        mov     ch, al
        mov     al, [acbyte]
        shr     al, cl
        mov     [acbyte], al
        dec     byte [accnt]
        mov     al, ch
        clc
        ret
.eof:   stc
        ret

; ADPCM step: code in AL -> [apred] (dword), [aidx]; EAX = new predictor. Same as ima1cs/ima2cs incl. the rail.
a_decode:
        movzx   edi, al                         ; code
        movzx   bx, byte [aidx]
        shl     bx, 1
        movzx   ecx, word [steptab+bx]          ; step
        cmp     byte [abits], 4
        jne near .two
        mov     eax, ecx
        shr     eax, 3                          ; d = step >> 3
        test    edi, 4
        jz near .b2
        add     eax, ecx
.b2:    test    edi, 2
        jz near .b1
        mov     edx, ecx
        shr     edx, 1
        add     eax, edx
.b1:    test    edi, 1
        jz near .bn
        mov     edx, ecx
        shr     edx, 2
        add     eax, edx
.bn:    mov     esi, edi
        and     esi, 8                          ; sign
        mov     bx, di
        and     bx, 7
        movsx   dx, byte [idx4+bx]
        jmp     .idx
.two:   mov     eax, ecx
        shr     eax, 1
        test    edi, 1
        jz near .m0
        add     eax, ecx
.m0:    mov     esi, edi
        and     esi, 2                          ; sign
        mov     dx, -1
        test    edi, 1
        jz near .idx
        mov     dx, 2
.idx:   movzx   bx, byte [aidx]
        add     bx, dx
        jns near .p1
        xor     bx, bx
.p1:    cmp     bx, 88
        jbe near .p2
        mov     bx, 88
.p2:    mov     [aidx], bl
        cmp     eax, 8000h
        jae near .rail
        mov     edx, [apred]
        test    esi, esi
        jz near .add
        sub     edx, eax
        jmp     .clamp
.add:   add     edx, eax
.clamp: cmp     edx, 32767
        jle near .c1
        mov     edx, 32767
.c1:    cmp     edx, -32768
        jge near .c2
        mov     edx, -32768
.c2:    mov     [apred], edx
        mov     eax, edx
        ret
.rail:  mov     edx, 32767
        test    esi, esi
        jz near .r2
        mov     edx, -32768
.r2:    mov     [apred], edx
        mov     eax, edx
        ret

; decode one sample and store its K interpolated PWM bytes in the ring (silence after the end of the data)
a_one_sample:
        cmp     dword [aleft], 0
        je near .sil
        call    a_next_code
        jc near .sil
        call    a_decode
        dec     dword [aleft]
        jmp     .have
.sil:   mov     dword [aleft], 0
        xor     eax, eax
.have:  mov     [acur32], eax                   ; current sample
        mov     edx, eax
        sub     edx, [aprev]                    ; (cur - prev) << 8 / K
        shl     edx, 8
        mov     eax, edx
        cdq
        movzx   ecx, word [ak]
        idiv    ecx
        mov     [astep], eax
        mov     eax, [aprev]
        shl     eax, 8
        mov     [aacc], eax
        mov     ax, [segring]
        mov     gs, ax
        movzx   cx, byte [ak]
.pt:    mov     eax, [aacc]
        add     eax, [astep]
        mov     [aacc], eax
        sar     eax, 8
        sar     eax, 8
        add     eax, 128
        jns near .u1
        xor     eax, eax
.u1:    cmp     eax, 255
        jle near .u2
        mov     eax, 255
.u2:    mov     bx, ax
        mov     al, [xlattab+bx]
        mov     bx, [afill]
        and     bx, RINGMASK
        mov     [gs:bx], al
        inc     word [afill]
        loop    .pt
        mov     eax, [acur32]
        mov     [aprev], eax
        ret

audio_hw_on:
        mov     ax, 3508h
        int     21h
        mov     [oldvec], bx
        mov     [oldvec+2], es
        push    cs
        pop     es
        mov     dword [mstick], 0
        mov     word [acc], 0
        mov     word [msacc], 0
        cli
        mov     dx, irq0a
        mov     ax, 2508h
        int     21h
        in      al, 61h
        or      al, 3                           ; speaker gate + data on
        out     61h, al
        mov     al, 90h                         ; ch2: LSB only, mode 0 one-shot = the DAC
        out     43h, al
        mov     al, [acur]
        out     42h, al
        mov     al, 34h                         ; ch0: mode 2 at the carrier rate
        out     43h, al
        mov     ax, [apit]
        out     40h, al
        mov     al, ah
        out     40h, al
        sti
        mov     byte [ahw], 1
        ret

; IRQ0 at the PWM carrier: restart the one-shot with the duty fetched on the previous tick, fetch the next one
irq0a:
        push    ax
        push    bx
        mov     al, [cs:acur]
        out     42h, al
        cmp     byte [cs:apaused], 0
        jne near .clk
        mov     bx, [cs:aplay]
        cmp     bx, [cs:afill]
        je near .clk                            ; underrun: hold the last duty instead of replaying old data
        push    ds
        mov     ds, [cs:segring]
        and     bx, RINGMASK
        mov     al, [bx]
        pop     ds
        inc     word [cs:aplay]
        cmp     byte [cs:amuted], 0
        jne near .clk
        mov     [cs:acur], al
.clk:   mov     ax, [cs:msacc]                  ; millisecond clock: += 1000 / tickhz per tick
        add     ax, 1000
        cmp     ax, [cs:tickhz]
        jb near .nm
        sub     ax, [cs:tickhz]
        inc     dword [cs:mstick]
.nm:    mov     [cs:msacc], ax
        mov     ax, [cs:apit]
        add     [cs:acc], ax
        jc near .chain                          ; every 65536 PIT counts: the BIOS 18.2 Hz tick
        mov     al, 20h
        out     20h, al
        pop     bx
        pop     ax
        iret
.chain: pop     bx
        pop     ax
        jmp     far [cs:oldvec]

; ============================================================================ the play loop
play:
        mov     dword [played], 0
        mov     dword [late], 0
        mov     dword [skipped], 0
        mov     dword [dropped], 0
        mov     dword [worksum], 0
        mov     dword [workmax], 0
        mov     dword [aheadn], 0
        mov     dword [vswork], 0
        call    vs_calibrate
.again: mov     dword [qn], 0
        mov     word [qhead], 0
        mov     eax, [mstick]
        mov     [tstart], eax
        mov     di, st_mov
        mov     eax, [mvfirst]                  ; first record: straight from the ring when it is still there, else from the disk
        call    st_restart
        mov     dword [fr], 0
        ; the screen starts black; the first record of a movie is always a key frame
.frame: mov     eax, [fr]
        cmp     eax, [nframes]
        jae     near .endloop
        mov     byte [skipthis], 0
        cmp     byte [freerun], 0
        jne     .prep
        call    set_due                         ; due = tstart + fr * 1000 / fps  (the clock is the sound's when there is sound)
        call    lag_check                       ; behind? -> skip this picture's display / jump to a key frame (CF = fr changed)
        jc      near .frame
.prep:  cmp     dword [qn], 0                   ; already decoded ahead during an earlier idle time?
        jne     .have
        mov     byte [pinl], 1                  ; (this one is on the critical path)
        call    prep_one                        ; decompress BEFORE the due time; then idle; then only vsync + writes remain
        jnc     .have
        jmp     near .endloop                   ; the file ended early
.have:  cmp     byte [freerun], 0
        jne     .keys
        cmp     byte [skipthis], 0
        jne     .keys                           ; late: no waiting, no idle work, no vsync - the next picture follows at once
.wt:    call    audio_service
        call    ahead_step                      ; idle: decode the next record(s) ahead
        call    bg_load                         ; idle time: top up the rings (never delays the frame)
        mov     eax, [mstick]
        cmp     eax, [due]
        jae     .latechk
        mov     ah, 1
        int     16h
        jz      .wt
.latechk:
        mov     eax, [mstick]
        movzx   ecx, word [fps]
        push    eax
        mov     eax, 1000
        xor     edx, edx
        div     ecx
        add     eax, [due]
        mov     ebx, eax
        pop     eax
        cmp     eax, ebx
        jbe     .keys
        inc     dword [late]
.keys:  mov     ah, 1
        int     16h
        jz      near .nokey
        xor     ah, ah
        int     16h
        cmp     al, 27
        jne     .k1
        mov     byte [quit], 1
        jmp     near .endloop
.k1:    or      al, 20h
        cmp     al, 'm'
        jne     .k2
        xor     byte [amuted], 1
        jmp     .nokey
.k2:    cmp     al, ' '
        jne     .nokey
        mov     eax, [mstick]
        mov     [ptime], eax
        mov     byte [apaused], 1
.pw:    mov     ah, 0
        int     16h
        cmp     al, 27
        je      .pq
        mov     byte [apaused], 0
        mov     eax, [mstick]
        sub     eax, [ptime]
        add     [tstart], eax
        jmp     .nokey
.pq:    mov     byte [apaused], 0
        mov     byte [quit], 1
        jmp     near .endloop
.nokey: call    audio_service
        mov     eax, [mstick]
        mov     [tw0], eax
        mov     dword [vsw], 0
        mov     bx, [qhead]
        add     bx, bx
        movzx   eax, word [qms+bx]
        mov     [curms], eax                    ; decode time of the frame about to be shown
        movzx   eax, word [qinl+bx]
        mov     [curinl], eax
        call    show_frame
..@frame_done:
        mov     eax, [mstick]
        sub     eax, [tw0]
        sub     eax, [vsw]                      ; screen writes (no vsync wait)
        mov     ebx, eax
        add     eax, [curms]                    ; total work = decompress (incl. blocking disk reads) + writes
        add     [worksum], eax
        cmp     dword [curinl], 0
        je      .cr
        mov     eax, [curms]
        add     eax, ebx
        jmp     .cm
.cr:    mov     eax, ebx                        ; decoded ahead: only the writes are on the critical path
.cm:    cmp     eax, [workmax]
        jbe     .nm
        mov     [workmax], eax
.nm:    inc     dword [fr]
        inc     dword [played]
        jmp     near .frame
.endloop:
        cmp     byte [quit], 0
        jne     .out
        cmp     byte [loopflag], 0
        je      .out
        cmp     byte [aon], 0
        je      near .again
        call    audio_rewind
        jmp     near .again
.out:   mov     eax, [mstick]
        mov     [tend], eax
        ret

set_due:
        mov     eax, [fr]
        imul    eax, 1000
        xor     edx, edx
        movzx   ecx, word [fps]
        div     ecx
        add     eax, [tstart]
        mov     [due], eax
        ret

; Sound/picture sync. The clock ([mstick]) runs from the sound interrupt, so the sound is the master. When the picture is behind by
; L frames, the display of up to min(L,3) pictures in a row is skipped (they are still applied to the screen so it stays correct, but
; without the vsync wait and the idle work), then one picture is shown normally: the skips are spread EVENLY (1 of 2, 2 of 3, 3 of 4)
; instead of a burst. When the lag reaches 6+ frames and a key frame lies inside the lag, the player jumps to the last such key frame
; (the frames before it are never decoded; /d forbids jumping).
lag_check:
        mov     eax, [mstick]
        sub     eax, [due]
        jg      .behind
        mov     dword [skipcnt], 0
        clc
        ret
.behind:
        mov     ebx, eax
        mov     eax, 1000
        xor     edx, edx
        movzx   ecx, word [fps]
        div     ecx
        mov     ecx, eax                        ; one frame in ms
        mov     eax, ebx
        xor     edx, edx
        div     ecx                             ; EAX = lag in frames
        cmp     eax, 6
        jb      .skip
        cmp     byte [nodrop], 0
        jne     .skip
        push    eax
        call    seek_key
        pop     eax
        jnc     .jumped
.skip:  cmp     eax, 3
        jbe     .l3
        mov     eax, 3
.l3:    cmp     [skipcnt], eax
        jae     .show
        inc     dword [skipcnt]
        mov     byte [skipthis], 1
        inc     dword [skipped]
        clc
        ret
.show:  mov     dword [skipcnt], 0
        clc
        ret
.jumped:
        mov     dword [skipcnt], 0
        stc
        ret

; EAX = lag in frames: walk the record headers ahead of the reader (no decoding) and move to the last key record among the next EAX
; records. CF set when there is none (or the data is not within half a ring).
seek_key:
        mov     ecx, [nframes]
        sub     ecx, [fr]
        sub     ecx, [qn]                       ; (the records in the decode-ahead queue are already past the reader)
        dec     ecx                             ; records after the next one
        jbe     near .none
        cmp     eax, ecx
        jbe     .n1
        mov     eax, ecx
.n1:    mov     [skn], eax
        mov     di, st_mov
        mov     dword [skpos], 0
        mov     dword [skbest], 0
        mov     dword [skbpos], 0
        mov     dword [skj], 0
.l:     mov     eax, [skj]
        cmp     eax, [skn]
        ja      .done
        mov     ecx, [skpos]
        add     ecx, 5
        mov     eax, [di+S_SIZE]
        shr     eax, 1
        cmp     ecx, eax
        ja      .done                           ; never read further than half a ring ahead
        call    st_need                         ; the header must be in the ring (may read from the disk)
        jc      .done
        mov     eax, [di+S_ROFF]
        add     eax, [skpos]
        cmp     eax, [di+S_SIZE]
        jb      .o
        sub     eax, [di+S_SIZE]
.o:     call    rec_hdr
        mov     al, [fs:esi]
        movzx   ecx, word [fs:esi+1]
        mov     edx, [skj]
        or      edx, [qn]
        jz      .nk                             ; (the very next record is no gain unless frames are queued)
        test    al, 2
        jnz     .nk                             ; a diff record
        mov     edx, [skj]
        mov     [skbest], edx
        mov     edx, [skpos]
        mov     [skbpos], edx
.nk:    add     ecx, 5
        add     [skpos], ecx
        inc     dword [skj]
        jmp     .l
.done:  cmp     dword [skbest], 0
        je      .none
        mov     ecx, [skbpos]                   ; all of it was seen by st_need
        call    st_eat
        mov     eax, [skbest]
        add     eax, [qn]                       ; the queued (decoded but never shown) frames are dropped too
        mov     dword [qn], 0
        add     [fr], eax
        add     [dropped], eax
        clc
        ret
.none:  stc
        ret

; ============================================================================ statistics (after the text mode is back)
print_stats:
        mov     dx, msg_played
        call    print_str
        mov     eax, [played]
        call    print_dec
        mov     dx, msg_of
        call    print_str
        mov     eax, [nframes]
        call    print_dec
        mov     dx, msg_frames
        call    print_str
        mov     eax, [played]
        test    eax, eax
        jz      .nt
        mov     dx, msg_avg
        call    print_str
        mov     eax, [worksum]
        imul    eax, 10
        xor     edx, edx
        div     dword [played]
        xor     edx, edx
        mov     ebx, 10
        div     ebx
        push    edx
        call    print_dec
        mov     dl, '.'
        mov     ah, 2
        int     21h
        pop     eax
        call    print_dec
        mov     dx, msg_max
        call    print_str
        mov     eax, [workmax]
        call    print_dec
        mov     dx, msg_late
        call    print_str
        mov     eax, [late]
        call    print_dec
        mov     dx, msg_skip
        call    print_str
        mov     eax, [skipped]
        call    print_dec
        mov     dx, msg_drop
        call    print_str
        mov     eax, [dropped]
        call    print_dec
        mov     dx, msg_ahead
        call    print_str
        mov     eax, [aheadn]
        call    print_dec
        mov     dx, msg_vsw
        call    print_str
        mov     eax, [vswork]
        call    print_dec
        cmp     byte [freerun], 0
        je      .nt
        mov     dx, msg_sust
        call    print_str
        mov     eax, [worksum]
        test    eax, eax
        jnz     .ws
        inc     eax
.ws:    mov     ebx, eax
        mov     eax, [played]
        imul    eax, 1000
        xor     edx, edx
        div     ebx
        call    print_dec
        mov     dx, msg_fps
        call    print_str
.nt:    mov     dx, msg_crlf
        call    print_str
        mov     dx, msg_disk1                   ; loading impact
        call    print_str
        mov     eax, [nreads]
        call    print_dec
        mov     dx, msg_disk2
        call    print_str
        mov     eax, [nbytes]
        shr     eax, 10
        call    print_dec
        mov     dx, msg_disk3
        call    print_str
        mov     eax, [readms]
        call    print_dec
        mov     dx, msg_disk4
        call    print_str
        mov     eax, [readmax]
        call    print_dec
        mov     dx, msg_disk5
        call    print_str
        mov     eax, [nstall]
        call    print_dec
        mov     dx, msg_disk6
        call    print_str
        mov     eax, [forced]
        call    print_dec
        mov     dx, msg_crlf
        call    print_str
        ret

; ============================================================================ data
steptab         dw 7,8,9,10,11,12,13,14,16,17,19,21,23,25,28,31,34,37,41,45,50,55,60,66,73,80,88,97,107,118,130,143
                dw 157,173,190,209,230,253,279,307,337,371,408,449,494,544,598,658,724,796,876,963,1060,1166,1282,1411
                dw 1552,1707,1878,2066,2272,2499,2749,3024,3327,3660,4026,4428,4871,5358,5894,6484,7132,7845,8630,9493
                dw 10442,11487,12635,13899,15289,16818,18500,20350,22385,24623,27086,29794,32767
idx4            db -1,-1,-1,-1,2,4,6,8


msg_v86n        db 'V86 mode (EMM386/QEMM/Windows): extended memory through XMS block moves - works, but boot without EMM386 for the best speed', 13, 10, '$'
msg_v86         db 'the CPU is already in protected/V86 mode (EMM386, QEMM or Windows): unreal mode is impossible. Boot with HIMEM.SYS only.', 13, 10, '$'
msg_noxms       db 'no XMS driver (load HIMEM.SYS) or A20 cannot be enabled (the built-in handler needs real mode: no EMM386/QEMM/Windows)', 13, 10, '$'
msg_noext       db 'no HIMEM.SYS and the BIOS reports no extended memory (INT 15h)', 13, 10, '$'
msg_a20         db 'no HIMEM.SYS and the A20 line cannot be enabled (tried port 92h, the BIOS and the keyboard controller): load HIMEM.SYS', 13, 10, '$'
msg_xi1         db 'no HIMEM.SYS: built-in extended memory + A20 handling (A20 by $'
msg_xi2         db 'port 92h$'
msg_xi3         db 'the BIOS$'
msg_xi4         db 'the keyboard controller$'
msg_xi5         db 'nothing to do: it was already on$'
msg_xi6         db ')', 13, 10, '$'
msg_open        db 'MOVIE or sound file missing or invalid.', 13, 10, '$'
msg_io          db 'file read error', 13, 10, '$'
msg_format      db 'not an SMV1 movie, or an unsupported depth (1, 2, 4 or 8 bit)', 13, 10, '$'
msg_size        db 'the picture must be at most 320x200', 13, 10, '$'
msg_mem         db 'not enough extended memory for the movie and sound (HIMEM.SYS block), or too little conventional memory', 13, 10, '$'
msg_mem2        db 'XMS found: $'
msg_mem3        db ' KB, at least needed: $'
msg_mem4        db ' KB (about 3 x the largest movie record + the sound ring); a smaller /m: or fewer resident drivers may help', 13, 10, '$'
msg_spk         db 'not a usable SPKA sound file (4-bit or 2-bit ADPCM, 1..22 kHz)', 13, 10, '$'
msg_corrupt     db 'corrupt frame record', 13, 10, '$'
msg_loading     db 'loading $'
ext_spk         db '.SPK', 0
swankey         db 'Swan@0x557Swan@0x557'      ; the key (twice: the 20-byte pattern of the XOR) - and the stamp
encr            db 0
xmsown          db 0
a20mine         db 0
a20meth         db 0
xi_free         dd 0
xi_alloc        dd 0
moviegiven      db 0
spkexplicit     db 0
cspkoff         dd 0
cspklen         dd 0
pat_smv         db '*.SMV', 0
dta             times 48 db 0
nltext          db 'NowLoading...'
msg_dm1         db 'disk speed about $'
msg_dm2         db ' KB/s; the rest of the movie needs about $'
msg_dm3         db ' ms of reading per frame (a frame lasts $'
msg_dm4         db ' ms)$'
msg_dmw         db ' - TOO SLOW for this disk, expect late frames; try /m: with more memory$'
msg_dm5         db ' KB/s; the whole movie is in memory$'
msg_ahead       db ', decoded ahead $'
msg_vsw         db ', decoded in retrace waits $'
msg_played      db 'frames played: $'
msg_of          db ' of $'
msg_frames      db ' ', '$'
msg_avg         db 13, 10, 'work per frame: avg $'
msg_max         db ' ms, max on the critical path $'
msg_late        db ' ms, late frames $'
msg_skip        db ', display skips $'
msg_drop        db ', frames dropped $'
msg_sust        db 13, 10, 'free-run: this PC sustains about $'
msg_fps         db ' fps', '$'
msg_crlf        db 13, 10, '$'
msg_plan1       db 'memory: movie ring $'
msg_plan2       db ' KB $'
msg_resident    db '(the whole movie fits), $'
msg_stream      db '(streamed), $'
msg_plan3       db ' KB sound ring, read chunk $'
msg_plan3b      db ' KB, XMS found $'
msg_plan4       db ' KB', 13, 10, '$'
msg_disk1       db 'disk: $'
msg_disk2       db ' background reads, $'
msg_disk3       db ' KB, $'
msg_disk4       db ' ms reading in total, longest read $'
msg_disk5       db ' ms, blocking waits $'
msg_disk6       db ', forced top-ups $'

cfgkb           dd 65535                ; /m:KB  total extended memory budget (default: everything XMS has free, up to the 64 MB the XMS 2 calls can describe)
chunk           dw 16384                ; /c:KB  bytes per disk read
sndcap          dd 262144               ; sound ring size (at most)
prefill         dd 7FFFFFFFh            ; movie bytes loaded before the first frame (default: fill the whole ring; /p:KB)
rprefill        dd 196608               ; ... after a disk restart of a /l loop (no long pause inside the loop)
pltarget        dd 0
pldots          dd 0
chunk0          dw 0
nosync          db 0
plerr           db 0
v86             db 0
vlin            dd 0A0000h
segrec          dw 0
segspkv         dw 0
hdrtmp          times 8 db 0
xmb             times 16 db 0
xf_n            dd 0
xf_w            dd 0
xf_r1           dd 0
aslack          dd 0
vsper           dd 0
vsref           dd 0
vst0            dd 0
vsdl            dd 0
vslack          dd 0
vswork          dd 0
noaud           db 0
qflag           db 0
curlet          db 0
lastph          db 0FFh
bgbase          db 0
breath32        db 1,1,1,1,2,3,4,5,6,9,10,11,12,13,14,14,14,14,14,13,12,11,10,9,6,5,4,3,2,1,1,1
dac12           db 1,63,32,32, 2,59,27,27, 3,54,23,23, 4,50,19,19, 5,45,16,16, 20,41,12,12, 57,36,9,9, 58,32,6,6, 59,27,4,4, 60,23,2,2, 61,18,1,1, 62,14,0,0
prewr           dd 0
rdsz            dw 16384
amax            dw 32768
qk              dw 2
qs              dw 1
qhead           dw 0
qn              dd 0
pslot           dw 0
psseg           dw 0
pinl            db 0
qseg            dw 0, 0, 0
qtyp            dw 0, 0, 0
qrl             dw 0, 0, 0
qms             dw 0, 0, 0
qinl            dw 0, 0, 0
decrate         dd 0
aheadn          dd 0
curms           dd 0
curinl          dd 0
usKB            dd 1000
rmul            dd 256
pslack          dd 0
pfree           dd 0
bslack          dd 0
pt0             dd 0
dmus            dd 0
nodrop          db 0
skipthis        db 0
skipcnt         dd 0
skipped         dd 0
dropped         dd 0
skn             dd 0
skpos           dd 0
skbest          dd 0
skbpos          dd 0
skj             dd 0
prepok          db 0
sndprefill      dd 65536
estms           dd 10                   ; estimated ms of one disk read (adapts)
segld           dw 0
xmsfree         dw 0
tail            dd 0
movsz           dd 0
sndsz           dd 0
lowwater        dd 0
mvfirst         dd 0
reclen          dd 0
fbytes          dw 0
fgot            dw 0
ft0             dd 0
nreads          dd 0
nbytes          dd 0
readms          dd 0
readmax         dd 0
nstall          dd 0
forced          dd 0
st_mov          times 48 db 0
st_snd          times 48 db 0
hdrlen          dd 16
tbllen          dw 0
slq             dw 0
lfirst          dw 0
loff            dw 0
llen            dw 0
lent            dw 0
bcnt            db 0
sdesc           dw slut, scnt, sfc, sfo, ssym
odesc           dw olut, ocnt, ofc, ofo, osym
sfc             times 16 dw 0
sfo             times 16 dw 0
ofc             times 16 dw 0
ofo             times 16 dw 0
slut            times 4096 dw 0
olut            times 4096 dw 0
xt              times 2048 db 0
fastok          db 0
frow            dw 0
fxb             dw 0
vsw             dd 0
tp0             dd 0
tprep           dd 0
hsym            dw 0
hlen            dw 0
hbk             dw 0
coffs           times 18 dw 0
slen            times 520 db 0
olen            times 32 db 0
scnt            times 16 dw 0
ssym            times 519 dw 0
ocnt            times 16 dw 0
osym            times 26 dw 0
obase           dw 1,2,3,4,5,7,9,13,17,25,33,49,65,97,129,193,257,385,513,769,1025,1537,2049,3073,4097,6145
obits           db 0,0,0,0,1,1,2,2,3,3,4,4,5,5,6,6,7,7,8,8,9,9,10,10,11,11
moviename       db 'MOVIE.SMV'
                times 57 db 0                   ; default movie (a file name argument overwrites it)
spkname         times 66 db 0
loopflag        db 0
freerun         db 0
quit            db 0
segraw          dw 0
segring         dw 0
xmsent          dd 0
xmsok           db 0
a20on           db 0
xmslock         db 0
xmsh            dw 0
xmsaddr         dd 0
needkb          dw 0
movsize         dd 0
spksize         dd 0
spkoff          dd 0
movh            dw 0
spkh            dw 0
ldh             dw 0
ldn             dw 0
ldptr           dd 0
mvbase          dd 0
spkbase         dd 0
mvframes        dd 0
palptr          dd 0
bpp             db 0
ppb             db 0
pmask           db 0
vw              dw 0
vh              dw 0
fps             dw 30
nframes         dd 0
rowbytes        dw 0
xoff            dw 0
yoff            dw 0
vbase           dd 0
fptr            dd 0
ftype           db 0
rlen            dw 0
dend            dw 0
xb              dw 0
curx            dw 0
cury            dw 0
vptr            dd 0
dpos            dd 0
dn              dd 0
fr              dd 0
mstick          dd 0
acc             dw 0
oldvec          dd 0
thw             db 0
ahw             db 0
vhw             db 0
tstart          dd 0
tend            dd 0
tw0             dd 0
due             dd 0
ptime           dd 0
played          dd 0
late            dd 0
worksum         dd 0
workmax         dd 0
aon             db 0
arate           dw 0
abits           db 4
atotal          dd 0
aleft           dd 0
aptr            dd 0
aend            dd 0
ak              dw 1
apit            dw 0
tickhz          dw 0
msacc           dw 0
xlattab         times 256 db 0
accnt           db 0
acbyte          db 0
apred           dd 0
aprev           dd 0
acur32          dd 0
astep           dd 0
aacc            dd 0
aidx            db 0
aplay           dw 0
afill           dw 0
acur            db 0
apaused         db 0
amuted          db 0
asvc            dw 0
kanjifont:
        db 000h,000h,000h,000h,000h,000h,000h,000h,000h,003h,007h,007h,007h,00Eh,00Eh,01Ch
        db 000h,000h,000h,000h,000h,000h,01Ch,01Ch,01Ch,09Ch,01Ch,01Ch,01Ch,01Ch,01Ch,01Ch
        db 000h,000h,000h,000h,000h,000h,000h,000h,000h,0E0h,070h,038h,038h,01Ch,01Ch,000h
        db 000h,000h,000h,000h,000h,000h,000h,000h,000h,03Fh,03Fh,000h,001h,001h,003h,003h
        db 000h,000h,000h,000h,000h,038h,038h,070h,070h,0FFh,0FFh,0E0h,0C0h,0C1h,0C1h,081h
        db 000h,000h,000h,000h,000h,000h,000h,000h,000h,0FEh,0FEh,0E0h,0E0h,0C0h,0C0h,0C0h
        db 000h,000h,000h,000h,000h,006h,00Eh,007h,03Fh,001h,001h,001h,003h,007h,007h,00Fh
        db 000h,000h,000h,000h,000h,000h,01Fh,01Fh,0FCh,0DCh,0DCh,0DCh,09Fh,09Fh,09Ch,0DCh
        db 000h,000h,000h,000h,000h,018h,0FCh,0F0h,000h,000h,000h,000h,0FEh,0FCh,0F0h,0F0h
        db 000h,000h,000h,000h,000h,000h,006h,007h,007h,03Fh,001h,001h,001h,003h,007h,007h
        db 000h,000h,000h,000h,000h,000h,003h,003h,03Fh,0FFh,0E3h,0DFh,0DFh,087h,087h,03Fh
        db 000h,000h,000h,000h,000h,000h,080h,080h,0FEh,0FCh,080h,0FCh,0FCh,000h,000h,0FEh
        db 000h,000h,000h,000h,000h,000h,000h,000h,00Fh,01Fh,01Ch,01Ch,01Ch,01Ch,01Ch,01Ch
        db 000h,000h,000h,000h,000h,01Ch,01Ch,01Ch,0FFh,0FFh,01Ch,01Ch,01Ch,01Ch,01Ch,01Ch
        db 000h,000h,000h,000h,000h,000h,000h,000h,0F8h,0FCh,01Ch,01Ch,01Ch,01Ch,01Ch,01Ch
        db 01Ch,000h,000h,000h,000h,000h,000h,007h,03Fh,01Eh,000h,000h,000h,000h,000h,000h
        db 01Ch,01Ch,01Dh,01Bh,00Fh,01Fh,0FCh,0F0h,0C0h,000h,000h,000h,000h,000h,000h,000h
        db 070h,0F0h,0E0h,0C0h,080h,000h,000h,000h,000h,000h,000h,000h,000h,000h,000h,000h
        db 007h,003h,000h,000h,000h,000h,003h,01Fh,00Eh,000h,000h,000h,000h,000h,000h,000h
        db 083h,0E7h,0FFh,03Fh,03Fh,07Bh,0F0h,0C0h,000h,000h,000h,000h,000h,000h,000h,000h
        db 080h,080h,000h,000h,080h,0E0h,0F8h,07Ch,018h,000h,000h,000h,000h,000h,000h,000h
        db 01Fh,03Fh,007h,007h,007h,007h,007h,007h,007h,000h,000h,000h,000h,000h,000h,000h
        db 0D8h,038h,038h,038h,070h,070h,0F0h,0E0h,000h,000h,000h,000h,000h,000h,000h,000h
        db 0F0h,0F0h,0F0h,0F0h,0F0h,0F0h,0F0h,0F0h,070h,000h,000h,000h,000h,000h,000h,000h
        db 00Fh,01Fh,03Fh,007h,007h,007h,007h,007h,007h,007h,000h,000h,000h,000h,000h,000h
        db 0CEh,0EEh,0EFh,07Fh,01Fh,03Bh,071h,0F0h,060h,000h,000h,000h,000h,000h,000h,000h
        db 038h,038h,0FEh,0FCh,038h,0B8h,0B8h,038h,0F8h,0F0h,000h,000h,000h,000h,000h,000h
        db 01Fh,01Fh,01Ch,000h,000h,000h,000h,000h,000h,000h,000h,000h,000h,000h,000h,000h
        db 0FFh,0FFh,01Ch,01Ch,01Ch,01Ch,01Ch,01Ch,01Ch,000h,000h,000h,000h,000h,000h,000h
        db 0FCh,0FCh,01Ch,000h,000h,000h,000h,000h,000h,000h,000h,000h,000h,000h,000h,000h
kanjifont2:
        db 000h,000h,000h,000h,000h,000h,000h,000h,000h,003h,007h,007h,007h,00Eh,00Eh,01Ch
        db 000h,000h,000h,000h,000h,000h,01Ch,01Ch,01Ch,09Ch,01Ch,01Ch,01Ch,01Ch,01Ch,01Ch
        db 000h,000h,000h,000h,000h,000h,000h,000h,000h,0E0h,070h,038h,038h,01Ch,01Ch,000h
        db 000h,000h,000h,000h,000h,000h,000h,000h,000h,03Fh,03Fh,000h,001h,001h,003h,003h
        db 000h,000h,000h,000h,000h,038h,038h,070h,070h,0FFh,0FFh,0E0h,0C0h,0C1h,0C1h,081h
        db 000h,000h,000h,000h,000h,000h,000h,000h,000h,0FEh,0FEh,0E0h,0E0h,0C0h,0C0h,0C0h
        db 000h,000h,000h,000h,000h,000h,007h,007h,007h,007h,03Fh,01Fh,007h,007h,007h,007h
        db 000h,000h,000h,000h,000h,000h,000h,01Fh,01Fh,01Ch,0FCh,0DCh,01Ch,01Fh,01Fh,0FCh
        db 000h,000h,000h,000h,000h,000h,018h,0FCh,0F0h,000h,000h,000h,000h,0FEh,0FCh,0F0h
        db 000h,000h,000h,000h,000h,000h,000h,000h,01Fh,000h,000h,00Fh,00Fh,000h,03Fh,03Fh
        db 000h,000h,000h,000h,000h,000h,038h,038h,0FFh,078h,038h,0FFh,0FFh,070h,0FFh,0FFh
        db 000h,000h,000h,000h,000h,000h,000h,000h,0FCh,000h,000h,0F8h,0F8h,000h,0FCh,0FEh
        db 000h,000h,000h,000h,000h,000h,000h,000h,00Fh,01Fh,01Ch,01Ch,01Ch,01Ch,01Ch,01Ch
        db 000h,000h,000h,000h,000h,01Ch,01Ch,01Ch,0FFh,0FFh,01Ch,01Ch,01Ch,01Ch,01Ch,01Ch
        db 000h,000h,000h,000h,000h,000h,000h,000h,0F8h,0FCh,01Ch,01Ch,01Ch,01Ch,01Ch,01Ch
        db 01Ch,000h,000h,000h,000h,000h,000h,007h,03Fh,01Eh,000h,000h,000h,000h,000h,000h
        db 01Ch,01Ch,01Dh,01Bh,00Fh,01Fh,0FCh,0F0h,0C0h,000h,000h,000h,000h,000h,000h,000h
        db 070h,0F0h,0E0h,0C0h,080h,000h,000h,000h,000h,000h,000h,000h,000h,000h,000h,000h
        db 007h,003h,000h,000h,000h,000h,003h,01Fh,00Eh,000h,000h,000h,000h,000h,000h,000h
        db 083h,0E7h,0FFh,03Fh,03Fh,07Bh,0F0h,0C0h,000h,000h,000h,000h,000h,000h,000h,000h
        db 080h,080h,000h,000h,080h,0E0h,0F8h,07Ch,018h,000h,000h,000h,000h,000h,000h,000h
        db 007h,03Fh,03Fh,007h,007h,007h,007h,007h,03Fh,01Eh,000h,000h,000h,000h,000h,000h
        db 0FCh,098h,038h,038h,038h,070h,070h,0F0h,0E0h,000h,000h,000h,000h,000h,000h,000h
        db 0F0h,0F0h,0F0h,0F0h,0F0h,0F0h,0F0h,0F0h,0F0h,070h,000h,000h,000h,000h,000h,000h
        db 001h,001h,003h,007h,007h,00Eh,03Ch,018h,000h,000h,000h,000h,000h,000h,000h,000h
        db 0E0h,0C0h,0FFh,0FFh,060h,070h,078h,030h,007h,007h,000h,000h,000h,000h,000h,000h
        db 0E0h,0E0h,0FCh,0FCh,0E0h,0E0h,0E0h,0E0h,0E0h,0E0h,000h,000h,000h,000h,000h,000h
        db 01Fh,01Fh,01Ch,000h,000h,000h,000h,000h,000h,000h,000h,000h,000h,000h,000h,000h
        db 0FFh,0FFh,01Ch,01Ch,01Ch,01Ch,01Ch,01Ch,01Ch,000h,000h,000h,000h,000h,000h,000h
        db 0FCh,0FCh,01Ch,000h,000h,000h,000h,000h,000h,000h,000h,000h,000h,000h,000h,000h
