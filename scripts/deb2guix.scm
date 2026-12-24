#!/usr/bin/env -S guile -e main -s
!#
;;; Create and update Guix packages that repackage upstream .deb files.
;;;
;;;   deb2guix.scm update [NAME ...] [--check]
;;;   deb2guix.scm generate NAME URL_TEMPLATE VERSION [--description TEXT]

(use-modules (ice-9 format)
             (ice-9 ftw)
             (ice-9 match)
             (ice-9 popen)
             (ice-9 rdelim)
             (ice-9 regex)
             (json)
             (rnrs bytevectors)
             (srfi srfi-1)
             (srfi srfi-13))

(define %script-dir (dirname (canonicalize-path (current-filename))))
(define %guix-root (dirname %script-dir))
(define %registry (string-append %script-dir "/debs.json"))
(define %b32 "0123456789abcdfghijklmnpqrsvwxyz")
(define %ua "Mozilla/5.0 deb2guix")

(define (run-capture . args)
  (catch #t
    (lambda ()
      (let* ((port (apply open-pipe* OPEN_READ args))
             (out (get-string-all port))
             (status (close-pipe port)))
        (cons (status:exit-val status) (or out ""))))
    (lambda _ #f)))

(define (run-ok . args)
  (zero? (apply system* args)))

(define (jref obj key)
  (match (assoc key obj)
    ((_ . v) v)
    (_ #f)))

(define (temp-directory)
  (match (run-capture "mktemp" "-d")
    ((0 . out) (string-trim-right out #\newline))
    (_ (format (current-error-port) "cannot create temporary directory~%")
       (exit 1))))

(define (hex-nibble c)
  (cond ((char<=? #\0 c #\9)
         (- (char->integer c) (char->integer #\0)))
        ((char<=? #\a c #\f)
         (+ 10 (- (char->integer c) (char->integer #\a))))
        ((char<=? #\A c #\F)
         (+ 10 (- (char->integer c) (char->integer #\A))))
        (else #f)))

(define (hex->bytevector hex)
  (let* ((chars (string->list hex))
         (bv (make-bytevector (quotient (length chars) 2))))
    (let loop ((rest chars) (i 0))
      (if (null? rest)
          bv
          (begin
            (bytevector-u8-set!
             bv i
             (logior (ash (hex-nibble (car rest)) 4)
                     (hex-nibble (cadr rest))))
            (loop (cddr rest) (+ i 1)))))))

(define (bytevector->nix-base32 bv)
  (let* ((len (bytevector-length bv))
         (n (quotient (+ (* len 8) 4) 5)))
    (list->string
     (map (lambda (i)
            (let* ((b (* i 5))
                   (j (quotient b 8))
                   (k (remainder b 8))
                   (c (logior (ash (bytevector-u8-ref bv j) (- k))
                              (if (< (+ j 1) len)
                                  (ash (bytevector-u8-ref bv (+ j 1)) (- 8 k))
                                  0))))
              (string-ref %b32 (logand c 31))))
          (iota n (- n 1) -1)))))

(define (sha256-nix-base32 file)
  (match (run-capture "sha256sum" file)
    ((0 . out)
     (bytevector->nix-base32
      (hex->bytevector (car (string-split out #\space)))))
    (_ (format (current-error-port) "cannot hash ~a~%" file)
       (exit 1))))

(define (download url dest)
  (unless (run-ok "curl" "-fLsS" "-A" %ua "-o" dest url)
    (format (current-error-port) "failed to download ~a~%" url)
    (exit 1))
  (sha256-nix-base32 dest))

(define (fetch-text url)
  (match (run-capture "curl" "-fLsS" "-A" %ua url)
    ((0 . text) text)
    (_ (format (current-error-port) "failed to fetch ~a~%" url)
       (exit 1))))

(define (latest-version entry)
  (let ((latest (jref entry "latest")))
    (cond
     ((jref latest "redirect")
      => (lambda (url)
           (match (run-capture "curl" "-fLsS" "-A" %ua "-o" "/dev/null"
                               "-w" "%{url_effective}" "-L" url)
             ((0 . final)
              (let* ((rx (make-regexp (jref latest "version_regex")))
                     (m (regexp-exec rx final)))
                (if m
                    (match:substring m 1)
                    (begin
                      (format (current-error-port)
                              "cannot parse version from ~a~%" final)
                      (exit 1)))))
             (_ (format (current-error-port) "failed to resolve ~a~%" url)
                (exit 1)))))
     ((jref latest "json")
      => (lambda (url)
           (let* ((text (fetch-text url))
                  (obj (call-with-input-string text json->scm))
                  (key (jref latest "version_key")))
             (format #f "~a" (jref obj key)))))
     (else (format (current-error-port) "invalid latest configuration~%")
           (exit 1)))))

(define (replace-first text pattern replacement)
  (let* ((rx (make-regexp pattern))
         (m (regexp-exec rx text)))
    (if m
        (string-append (match:prefix m) replacement (match:suffix m))
        text)))

(define (module-version text)
  (let* ((m (regexp-exec (make-regexp "\\(version \"([^\"]*)\"\\)") text)))
    (if m
        (match:substring m 1)
        (begin (format (current-error-port) "cannot find module version~%")
               (exit 1)))))

(define (update-one registry name check?)
  (let ((entry (jref registry name)))
    (unless entry
      (format (current-error-port) "unknown package: ~a~%" name)
      (exit 1))
    (let* ((path (string-append %guix-root "/" (jref entry "module")))
           (text (call-with-input-file path get-string-all))
           (current (module-version text))
           (version (latest-version entry)))
      (format #t "~a: ~a -> ~a~%" name current version)
      (unless (and (string=? version current)
                   (not (string-contains text "(base32 \"000")))
        (unless check?
          (let* ((tmp (temp-directory))
                 (deb (string-append tmp "/" name ".deb"))
                 (url (string-replace-substring
                       (jref entry "url") "{version}" version))
                 (digest (download url deb))
                 (updated
                  (replace-first text "\\(version \"[^\"]*\"\\)"
                                 (format #f "(version ~s)" version))))
            (call-with-output-file path
              (lambda (port)
                (display
                 (replace-first updated "\\(base32 \"[^\"]*\"\\)"
                                (format #f "(base32 ~s)" digest))
                 port)))
            (run-ok "rm" "-rf" tmp)))))))

(define (update names check?)
  (let* ((registry (call-with-input-file %registry json->scm))
         (selected (if (pair? names) names (map car registry))))
    (for-each (lambda (name) (update-one registry name check?)) selected)))

(define (extract-deb deb dest)
  (let ((cwd (getcwd)))
    (chdir dest)
    (unless (run-ok "ar" "x" (canonicalize-path deb))
      (chdir cwd)
      (format (current-error-port) "could not extract ~a~%" deb)
      (exit 1))
    (let ((data (find (lambda (name)
                        (string-prefix? "data.tar" name))
                      (scandir dest))))
      (if data
          (unless (run-ok "tar" "-xf" data)
            (chdir cwd)
            (format (current-error-port) "could not unpack data archive~%")
            (exit 1))
          (begin
            (chdir cwd)
            (format (current-error-port) "could not find data.tar archive~%")
            (exit 1))))
    (chdir cwd)))

(define (directory-files dir)
  (filter-map
   (lambda (name)
     (and (not (member name '("." "..")))
          (let ((path (string-append dir "/" name)))
            (and (not (file-is-directory? path)) path))))
   (scandir dir)))

(define (walk-files dir)
  (append-map
   (lambda (path)
     (if (file-is-directory? path)
         (walk-files path)
         (list path)))
   (filter-map
    (lambda (name)
      (and (not (member name '("." "..")))
           (string-append dir "/" name)))
    (scandir dir))))

(define (elf-file? path)
  (catch #t
    (lambda ()
      (call-with-input-file path
        (lambda (port)
          (let ((head (get-bytevector-n port 4)))
            (and (= (bytevector-length head) 4)
                 (= (bytevector-u8-ref head 0) #x7f)
                 (= (bytevector-u8-ref head 1) 69)
                 (= (bytevector-u8-ref head 2) 76)
                 (= (bytevector-u8-ref head 3) 70)
                 (not (string-suffix? ".so" path)))))))
    (lambda _ #f)))

(define (generate-template name version uri root exe digest description)
  (format #f ";;; Generated by scripts/deb2guix.scm; `deb2guix.scm update ~a' refreshes
;;; the version and hash.
(define-module (slackwise packages ~a)
  #:use-module (guix gexp)
  #:use-module (guix packages)
  #:use-module (guix download)
  #:use-module (nonguix build-system chromium-binary)
  #:use-module ((nonguix licenses) #:prefix license:))

(define-public ~a
  (package
    (name ~s)
    (version ~s)
    (source
     (origin
       (method url-fetch)
       (uri (string-append ~a))
       (file-name (string-append ~s \"_\" version \"_amd64.deb\"))
       (sha256
        (base32 ~s))))
    (supported-systems '(\"x86_64-linux\"))
    (build-system chromium-binary-build-system)
    (arguments
     (list
      #:validate-runpath? #f
      #:wrapper-plan
      #~'((\"lib/~a/~a\" ((\"out\" \"/lib/~a\"))))
      #:phases
      #~(modify-phases %standard-phases
          (add-after 'binary-unpack 'setup-cwd
            (lambda _
              (mkdir-p \"lib\")
              (rename-file ~s \"lib/~a\")
              (when (file-exists? \"usr/share\")
                (copy-recursively \"usr/share\" \"share\"))
              (for-each
               (lambda (desktop)
                 (substitute* desktop
                   ((\"^Exec=[^ \\\\n]*\")
                    (string-append \"Exec=\" #$output \"/bin/~a\"))))
               (find-files \"share/applications\" \"\\\\\\\\.desktop$\"))))
          (add-after 'install 'symlink-binary
            (lambda _
              (mkdir-p (string-append #$output \"/bin\"))
              (symlink (string-append #$output \"/lib/~a/~a\")
                       (string-append #$output \"/bin/~a\")))))))
    (home-page \"FIXME\")
    (synopsis ~s)
    (description ~s)
    (license (license:nonfree \"FIXME\"))))
"
          name name name name version uri name digest name exe name root
          exe exe name exe exe description description))

(define (generate name url-template version description)
  (let* ((tmp (temp-directory))
         (deb (string-append tmp "/pkg.deb"))
         (url (string-replace-substring url-template "{version}" version))
         (digest (download url deb))
         (tree (string-append tmp "/tree")))
    (mkdir tree)
    (extract-deb deb tree)
    (let* ((marker-file
            (find (lambda (path)
                    (or (string-suffix? "/chrome_crashpad_handler" path)
                        (string-suffix? "/libffmpeg.so" path)))
                  (walk-files tree)))
           (marker (and marker-file (dirname marker-file)))
           (root (and marker (substring marker (+ (string-length tree) 1))))
           (elfs (if marker (filter elf-file? (directory-files marker)) '()))
           (exe (and (pair? elfs)
                     (basename
                      (car (sort elfs
                                 (lambda (a b)
                                   (> (stat:size (stat a))
                                      (stat:size (stat b))))))))))
      (if exe
          (let* ((needle "{version}")
                 (index (string-contains url-template needle))
                 (uri (if index
                          (format #f "~s version ~s"
                                  (substring url-template 0 index)
                                  (substring url-template
                                             (+ index (string-length needle))))
                          (format #f "~s" url-template)))
                 (out (string-append %guix-root
                                     "/slackwise/packages/" name ".scm"))
                 (description (or description name))
                 (text (generate-template name version uri root exe
                                          digest description)))
            (call-with-output-file out
              (lambda (port) (display text port)))
            (format #t "wrote ~a (root=~a, exe=~a)~%" out root exe)
            (format #t "add to debs.json: ~s~%"
                    (format #f "{\"~a\":{\"module\":\"slackwise/packages/~a.scm\",\"url\":\"~a\",\"latest\":\"FILL IN\"}}"
                            name name url-template)))
          (begin
            (format (current-error-port)
                    "no Electron/Chromium package layout found~%")
            (exit 1))))
    (run-ok "rm" "-rf" tmp)))

(define (usage)
  (display "Usage: deb2guix.scm update [NAME ...] [--check]\n"
           (current-error-port))
  (display "       deb2guix.scm generate NAME URL_TEMPLATE VERSION [--description TEXT]\n"
           (current-error-port))
  (exit 2))

(define (main args)
  (match (cdr args)
    (("update" . rest)
     (let loop ((rest rest) (names '()) (check? #f))
       (match rest
         (("--check" . more) (loop more names #t))
         ((name . more) (loop more (cons name names) check?))
         (() (update (reverse names) check?)))))
    (("generate" name template version . rest)
     (let loop ((rest rest) (description #f))
       (match rest
         (("--description" text . more) (loop more text))
         (() (generate name template version description))
         (_ (usage)))))
    (_ (usage))))
