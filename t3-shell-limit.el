;;; t3-shell-limit.el --- Resume or snooze after a usage limit -*- lexical-binding: t; -*-

;;; Commentary:

;; When a provider's usage limit stops a turn, T3 can resume the thread at the
;; reset, or snooze it until then.  This is stock's usage-limit notice: one
;; line in the shell with both choices, and the commands behind it.

;;; Code:

(require 't3-shell-client)
(require 't3-shell-session)
(require 't3-shell-ui)

(declare-function t3-shell-current-session "t3-shell")

(defun t3-shell-limit--state (session)
  "Describe the usage limit that stopped SESSION, or nil when none did.
The plist has :run and :reset, :passed when the reset is over, :schedule when T3
can act on it, and :resumes and :snoozed for what is arranged already."
  (when-let* ((row (t3-shell-session-row session))
              ((eq 'limited (car (t3-shell-row-status row)))))
    (let* ((reset (t3-shell-string (alist-get 'usageLimitResetAt row)))
           (run (alist-get 'latestRunId row))
           (time (t3-shell-time reset))
           (stopped (t3-shell-time (or (t3-shell-string (alist-get 'latestRunCompletedAt row))
                                       (t3-shell-string (alist-get 'updatedAt row)))))
           ;; The thread stream reports a change before the list of threads does.
           (recovery (let ((thread (t3-shell-session-thread session)))
                       (if (assq 'limitRecovery thread) (alist-get 'limitRecovery thread)
                         (alist-get 'limitRecovery row))))
           (mine (and reset (consp recovery) (equal run (alist-get 'runId recovery))
                      (equal reset (alist-get 'resetAt recovery))))
           (until (t3-shell-time (t3-shell-string (alist-get 'snoozedUntil row))))
           (passed (and time (time-less-p time nil))))
      (list :run run :reset reset :passed passed
            :schedule (and time (not (equal "settled" (alist-get 'settledOverride row)))
                           (null (alist-get 'pendingRuntimeRequest row))
                           (or (null stopped) (time-less-p stopped time)))
            :resumes (and mine (eq t (alist-get 'autoResume recovery)))
            :snoozed (and mine (not passed) (eq t (alist-get 'snooze recovery))
                          until (time-equal-p until time))))))

(defun t3-shell-limit--clock (timestamp)
  "TIMESTAMP as a clock time, with the weekday unless it is today.
More than six days away it has the date instead."
  (let ((time (t3-shell-time timestamp)))
    (format-time-string (cond ((equal (format-time-string "%F" time) (format-time-string "%F")) "%H:%M")
                              ((> (abs (float-time (time-subtract time nil))) (* 6 86400)) "%F %H:%M")
                              (t "%a %H:%M"))
                        time)))

(defun t3-shell-limit-block (session)
  "The notice shown while a usage limit holds SESSION, or nil."
  (when-let* ((state (t3-shell-limit--state session)))
    (let ((reset (plist-get state :reset)) (passed (plist-get state :passed)) (resumes (plist-get state :resumes)))
      (concat (propertize (concat "  ⏸ Usage limit reached · "
                                  (cond ((null (t3-shell-time reset)) "reset time unknown; send again to retry")
                                        ((and resumes (not passed)) (concat "resumes " (t3-shell-limit--clock reset)))
                                        (t (concat (if passed "reset " "resets ") (t3-shell-limit--clock reset)))))
                          'face 't3-shell-failed)
              (when (plist-get state :schedule)
                (concat "  "
                        (t3-shell-ui-button (cond (resumes "Cancel auto-resume") (passed "Resume now") (t "Resume at reset"))
                                            #'t3-shell-limit-resume "Let T3 continue this thread when the limit resets")
                        (unless passed
                          (concat " "
                                  (t3-shell-ui-button (if (plist-get state :snoozed) "Wake now" "Snooze until reset")
                                                      #'t3-shell-limit-snooze
                                                      "Move this thread to Snoozed until the limit resets")))))
              "\n\n"))))

(defun t3-shell-limit--change (key flag)
  "Set recovery KEY of the current thread to the opposite of its state's FLAG."
  (let* ((session (or (t3-shell-current-session) (user-error "Not in a T3 thread")))
         (state (or (t3-shell-limit--state session) (user-error "No usage limit holds this thread"))))
    (unless (plist-get state :schedule)
      (user-error (if (plist-get state :reset) "T3 cannot schedule this thread; send again to retry"
                    "The provider gave no reset time; send again to retry")))
    (when (and (eq key 'snooze) (plist-get state :passed))
      (user-error "The reset time has passed; resume the thread instead"))
    (let ((on (not (plist-get state flag))))
      (t3-shell-session-call
       session "thread-organize"
       `((action . "limit-recovery") (runId . ,(plist-get state :run)) (resetAt . ,(plist-get state :reset))
         (,key . ,(if on t :false)))
       (lambda (_result failure)
         (message "T3: %s"
                  (cond (failure failure)
                        ((eq key 'autoResume) (if on "This thread resumes when the limit resets" "Auto-resume cancelled"))
                        (on "Snoozed until the limit resets")
                        (t "Thread woken"))))))))

;;;###autoload
(defun t3-shell-limit-resume ()
  "Resume this thread when its usage limit resets, or cancel that.
After the reset, resume now."
  (declare (modes t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode))
  (interactive)
  (t3-shell-limit--change 'autoResume :resumes))

;;;###autoload
(defun t3-shell-limit-snooze ()
  "Snooze this thread until its usage limit resets, or wake it again."
  (declare (modes t3-shell-mode t3-shell-viewport-view-mode t3-shell-viewport-compose-mode))
  (interactive)
  (t3-shell-limit--change 'snooze :snoozed))

(provide 't3-shell-limit)
;;; t3-shell-limit.el ends here
