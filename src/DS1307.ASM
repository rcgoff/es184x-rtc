;Real-time clock set-reset based on DS1307/DS3231 chip
;L.Yadrennikov june-september 2025, sep-nov 2026

;DOS functions for time/date
;int 21h, AH=2Ah. get system date.
;int 21h, AH=2Bh. set system date.
;Date format for both functions:
;CX=year (1980-2099)
;DH=month (1-12)
;DL=day (1-31)

;2Ah (get date) returns:
;AL=day of week (0-6, 0-sunday)
;2Bh (set date) returns:
;AL=00 for valid date, FF for invalid.

;int 21h, AH=2Ch. get system time.
;int 21h, AH=2Dh. set system time.
;Time format:
;CH=hours (0-23)
;CL=minutes (0-59)
;DH=seconds (0-59)
;DL=hundredths of seconds (0-99)

;2Ch (get time) returns nothing
;2Dh (set time) returns:
;AL=00 for valid time, FF for invalid.

;time/date is stored in DS1307 and DS3231 as follows:
;The format is BCD
;Byte - Value
;0 Seconds (bit7=1 switches oscillator off)
;1 Minutes
;2 Hours (bit6=1 12hour mode, if so, bit5=1 PM)
;3 Day of week
;4 Day of month
;5 Month (in DS3231 bit7=1 is century byte)
;6 Year
;7 Control word
;8...3F - RAM.

cr       equ   0dh
lf       equ   0ah
cmd      equ   80h     ;command line tail
buf1     equ   0e0h    ;buffer for reading from RTC
buf2     equ   0f0h    ;buffer for comparing
stdout   equ   1
stderr   equ   2

extrn write_i2c_device:near
extrn read_i2c_device:near
extrn argc:near
extrn argv:near

TO_BUFF macro
;convert AL to bcd and write to buff
       call bin_to_bcd
       stosb
       endm

FROM_BUFF macro
;read buff to AL, convert from bcd to bin
       lodsb
       call bcd_to_bin
       endm

_TEXT segment word public 'CODE'
assume cs:_TEXT
org 100h
select proc near
       mov  bx,offset cmd    ;ES:BX points to command tail
       call argc        ;argument count
       cmp  al,2
       jne  synterr     ;if not exactly 2 arguments, error and exit
get_cmd:
       mov  ax,1        ;AX - arg.number, ES:BX - command tail as before
       call argv        ;returns addr in ES:BX and length in AX
                        ;check for argument correctness
       mov  cx,ax       ;length to cx for future string compare
       mov  di,offset todos                ;for string compare
       mov  dx,offset read_from_rtc        ;for future call
       db   3ch,todoslen     ;cmp  al,todoslen
       je   arg_common
                        ;if not todos,check fromdos
       mov  di,offset fromdos              ;for string compare
       mov  dx,offset write_to_rtc         ;for future call
       db   3ch,fromdoslen   ;cmp  al,fromdoslen
       jne  synterr     ;error if argument length not match
arg_common:             ;compare argument with proper strings
       cld              ;autoincrement
       mov  si,bx       ;es(=ds):si points to argument in command line
argcmp1:                ;arg compare & convert to lowercase if necessary
       lodsb            ;read 1 byte of cmd.line arg in al, inc si
       cmp  al,'A'
       jb   argcmp2
       cmp  al,'Z'
       ja   argcmp2
       add  al,'a'-'A'
argcmp2:
       scasb            ;compare 1 char of arg with respect.pattern, inc di
       jnz  synterr
       loop argcmp1
       call dx          ;call selected subroutine, return errorlevel
       or   ah,ah       ;check if it was reading w/errorlevel 0
       jnz  cexit       ;then quiet exit
axprn: cbw
       mov bx,ax
       shl bx,1
       mov bx,offset msglist[bx]
       mov cl,[bx]
       xor ch,ch
       mov dx,bx
       inc dx
       mov  bx,stdout
       or  al,al              ;check if errorlevel 0
       jz  printfnoerr        ;if yes, print to stdout
       mov  bx,stderr         ;std error handler
printfnoerr:
       mov  ah,40h            ;write function
       push ax                ;save errorlevel
       int  21h               ;go to ms-dos
       pop ax
cexit: mov ah,4ch
       int 21h                ;quit, return to DOS

synterr:
       mov al,3
       jmp short axprn

;error messages catalog
msglist label word
       dw  oksetmsg
       dw  i2cermsg
       dw  norunmsg
       dw  synterrmsg
select endp

write_to_rtc proc near
;return errorlevel in AX
       cld              ;autoincrement
       mov di,offset buf1
       mov ah,2ch       ;get time
       int 21h
       mov al,dh        ;seconds
       TO_BUFF
       mov al,cl        ;minutes
       TO_BUFF
       mov al,ch        ;hours
       TO_BUFF
       mov ah,2ah       ;get date
       int 21h
       or al,al         ;is week day sunday?
       jnz no_sunday
       mov al,7
no_sunday:
       stosb            ;weekday, no bin2bcd necessary
       mov al,dl        ;month day
       TO_BUFF
       mov al,dh        ;month
       TO_BUFF
       mov ax,cx        ;year
       sub ax,2000
       jnc xxi_century
       add al,100
xxi_century:
       TO_BUFF

       mov si,offset buf1
       xor bx,bx
       mov cx,7         ;write 7 bytes (00..06)
       mov ah,11010000b ;dev addr-w (ds1307)
       clc
       call write_i2c_device
       jc werr          ;exit with errorlevel 1 if error
       call check_running
       jc werr
       jz norun         ;all digits are unchanged -> clock isn't running
                        ;otherwise OK, print msg and normal exit
       xor al,al        ;errorlevel 0
       jmp short wexit
norun: mov al,2
       jmp short wexit
werr:  mov al,1
wexit: xor ah,ah        ;non-quiet mode in all cases
       ret
write_to_rtc endp

read_from_rtc proc near
       cld              ;autoincrement
       mov di,offset buf1
       call read_ds1307
       jc rerr
       call check_running
       jc rerr
       jz rnorun
       mov ah, 2ah      ;read and backup the date
       int 21h
       push cx
       push dx
;now let's get data in backward direction
       mov si,offset buf2+6
       FROM_BUFF        ;get year
       cbw
       cmp al,80
       ja xx_century
       add ax,100
xx_century:
       add ax,1900
       mov cx,ax        ;store year
       lodsb            ;read month to AL
       and al,7fh       ;clear DS3231 century byte
       call bcd_to_bin
       mov dh,al        ;store month
       lodsw            ;read day, skip weekday
       call bcd_to_bin
       mov dl,al        ;store day
       mov ah,2bh
       int 21h          ;set date
       or al,al         ;0=valid date
       jnz rdaterr
       FROM_BUFF
       mov ch,al        ;store hours
       FROM_BUFF
       mov cl,al        ;store minutes
       FROM_BUFF        ;get seconds in AL, AH=00 if OK
       xchg al,ah       ;seconds in AH, 00 in AL
       xchg dx,ax       ;store seconds in DH and hundreds of sec to 00 in DL
       mov ah,2dh
       int 21h          ;set time
       or al,al         ;0=valid time
rdaterr:
       pop dx
       pop cx           ;recall backed-up date
       jnz rseterr      ;if time not valid, restore date & mark an error
       mov ah,1         ;otherwise mark "Quiet OK exit"
       jmp short rexit
rerr:  mov ax,0001h     ;otherwise exit with errorlevel 1 (rerr)
       jmp short rexit
rnorun:
       mov ax,0002h
rexit: ret

rseterr:
       mov ah,2bh
       int 21h          ;restore old date if the time was wrong
       jmp short rerr
read_from_rtc endp

read_ds1307 proc near
;read 7 bytes from addr 0 (date & time)
;to address given in di
;if error, carry is set
       xor bx,bx
       mov cx,7         ;read 7 bytes (00..06)
       mov ax,11010000b SHL 8   ;ah=ds1307 addr-w,al=0 (not skip addr wrt)
       clc
       call read_i2c_device
       ret
read_ds1307 endp

delay_2sec proc near
;wait for 2 sec to ensure that RTC is running
;2 sec instead of 1 to prevent asyncronity...
;...of PC and RTC seconds' change issues.
;3 cases are possible:
;linear seconds increment
;59->0->1     1-59=-58
;58->59->0    0-58=-58
;so, if we get negative number (check by JC),we should add 60
       mov ah,2ch
       int 21h          ;get time,seconds in dh
       mov bl,dh
dloop: int 21h
       sub dh,bl
       jc add60
dcmp:  cmp dh,2
       jb  dloop
       ret

add60: add dh,60d
       jmp short dcmp
delay_2sec endp

check_running proc near
;returns ZF if comparison results are the same (RTC isn't runnning)
;returns CF if RTC read error
;CX on returns shows the byte where comparison fails or 0 if all the same
       call delay_2sec
       mov di,offset buf2
       call read_ds1307
       jc check_running_error
                        ;check if RTC is running, by comparison
       std              ;autodecrement
       mov cx,7         ;setup registers for string compare
       mov di,offset buf2+6
       mov si,offset buf1+6
       repe cmpsb       ;compare from year downto seconds
       clc
check_running_error:
       ret
check_running endp

bin_to_bcd      proc    near
;Convert a binary input in AL (less than 63h or 99 decimal)
;into a bcd value in AL.  AH destroyed.
;
        aam             ;ah=high digit bcd, al=low digit bcd
        db   0d5h
        db   10h        ;it's AAD with 10h base,al=bcd digit, ah=0
        ret
bin_to_bcd      endp

bcd_to_bin      proc    near
;
;   Bcd_to_bin converts two bcd nibbles in al (value <= 99.) to
;   a binary representation in al
;   ah is set to 00h if conversion ok
;   if source is wrong, al=0ffh on exit
        cmp  al,0a0h    ;test for higher BCD digit validity
        jae  bad_bcd
        db   0d4h
        db   10h        ;AAM with 10h base,ah=higher digit,al=lower one
        cmp  al,10d     ;test for lower BCD digit validity
        jae  bad_bcd
        aad             ;bcd2bin in al, 00 in ah
        ret
bad_bcd:
        mov  al,0ffh
        ret
bcd_to_bin      endp

synterrmsg db synterrmsglen
         db 'Syntax error, usage: DS1307 '
todos    db '/todos'
todoslen = $-todos
         db ' or DS1307 '
fromdos  db '/fromdos'
fromdoslen = $-fromdos
         db cr,lf,lf
synterrmsglen = $-synterrmsg-1
oksetmsg db oksetmsglen
         db 'RTC OK',cr,lf,lf
oksetmsglen = $-oksetmsg-1
norunmsg db norunmsglen
         db "RTC isn't running (bad quartz?)",cr,lf,lf
norunmsglen = $-norunmsg-1
i2cermsg db i2cermsglen
         db "RTC: I2C bus error",cr,lf,lf
i2cermsglen = $-i2cermsg-1

_TEXT ends

end select
