-- Drives Keepsake's window through macOS accessibility, for click-through testing.
-- Needs Accessibility permission for the app running the script.
--
--   osascript scripts/ui.applescript press <identifier> [nth]     click the nth control with that identifier (default 1)
--   osascript scripts/ui.applescript count <identifier>           how many such controls are showing
--   osascript scripts/ui.applescript center <identifier> [nth]    screen coordinates of a control's middle ("x y")
--   osascript scripts/ui.applescript menu <identifier> <item> [nth]  open a control's menu and choose an item
--   osascript scripts/ui.applescript type <text>                  type into whatever has focus
--   osascript scripts/ui.applescript key <return|escape|tab>      press a key
--   osascript scripts/ui.applescript list                         identifiers currently showing
--   osascript scripts/ui.applescript texts <part>                 visible text containing <part>
--   osascript scripts/ui.applescript search <text>                type into the search field and submit
--   osascript scripts/ui.applescript gotofolder <path>            in an open/save panel: go to a folder and confirm
--   osascript scripts/ui.applescript menuitems <identifier> [n]      list what a pop-up menu offers
--   osascript scripts/ui.applescript appmenu <menu> <item>        choose from the menu bar
--   osascript scripts/ui.applescript statusitem [item]            open the menu bar icon's menu (and choose an item)
--   osascript scripts/ui.applescript toolbar <button>             click a named toolbar button (Settings tabs)

-- Which app to drive. Normally Keepsake itself; set KEEPSAKE_PROCESS=KeepsakeTest to drive the
-- separately named test copy made by scripts/make-test-app.sh, leaving a running Keepsake alone.
on procName()
	set n to system attribute "KEEPSAKE_PROCESS"
	if n is "" then return "Keepsake"
	return n
end procName

on findAll(ident)
	set found to {}
	tell application "System Events" to tell process (my procName())
		repeat with w from 1 to (count of windows)
			set allElems to entire contents of window w
			repeat with i from 1 to count of allElems
				set e to item i of allElems
				try
					if (value of attribute "AXIdentifier" of e) is ident then set end of found to e
				end try
			end repeat
		end repeat
	end tell
	return found
end findAll

on run argv
	set verb to item 1 of argv
	tell application "System Events" to tell process (my procName()) to set frontmost to true
	delay 0.3
	if verb is "press" then
		set found to findAll(item 2 of argv)
		set n to 1
		if (count of argv) > 2 then set n to (item 3 of argv) as integer
		if (count of found) < n then return "MISSING " & (item 2 of argv) & " (found " & (count of found) & ")"
		try
			tell application "System Events" to perform action "AXPress" of (item n of found)
		on error
			-- The window redrew between finding the control and pressing it (its title is part of
			-- the reference, and it changes as counts change). Look again and press once more.
			delay 0.5
			set found to findAll(item 2 of argv)
			if (count of found) < n then return "MISSING " & (item 2 of argv) & " (found " & (count of found) & ")"
			tell application "System Events" to perform action "AXPress" of (item n of found)
		end try
		return "pressed " & (item 2 of argv)
	else if verb is "center" then
		set found to findAll(item 2 of argv)
		set n to 1
		if (count of argv) > 2 then set n to (item 3 of argv) as integer
		if (count of found) < n then return "MISSING"
		tell application "System Events"
			set p to position of (item n of found)
			set z to size of (item n of found)
		end tell
		return (((item 1 of p) + (item 1 of z) / 2) as integer as text) & " " & (((item 2 of p) + (item 2 of z) / 2) as integer as text)
	else if verb is "count" then
		return (count of findAll(item 2 of argv)) as text
	else if verb is "menu" then
		set found to findAll(item 2 of argv)
		set n to 1
		if (count of argv) > 3 then set n to (item 4 of argv) as integer
		if (count of found) < n then return "MISSING " & (item 2 of argv)
		set target to item n of found
		tell application "System Events"
			try
				perform action "AXShowMenu" of target
			on error
				perform action "AXPress" of target
			end try
			delay 0.6
			tell process (my procName())
				set hits to {}
				repeat with w from 1 to (count of windows)
					set allElems to entire contents of window w
					repeat with i from 1 to count of allElems
						set e to item i of allElems
						try
							if ((class of e) as text) is "menu item" and (name of e) is (item 3 of argv) then set end of hits to e
						end try
					end repeat
				end repeat
				if (count of hits) is 0 then
					key code 53
					return "MISSING menu item " & (item 3 of argv)
				end if
				click (item 1 of hits)
			end tell
		end tell
		return "chose " & (item 3 of argv)
	else if verb is "menuitems" then
		-- Lists what a pop-up menu offers: menuitems <identifier> [n]
		set found to findAll(item 2 of argv)
		set n to 1
		if (count of argv) > 2 then set n to (item 3 of argv) as integer
		if (count of found) < n then return "MISSING " & (item 2 of argv)
		set target to item n of found
		set names to {}
		tell application "System Events"
			try
				perform action "AXShowMenu" of target
			on error
				perform action "AXPress" of target
			end try
			delay 0.8
			tell process (my procName())
				repeat with w from 1 to (count of windows)
					set allElems to entire contents of window w
					repeat with i from 1 to count of allElems
						set e to item i of allElems
						try
							if ((class of e) as text) is "menu item" then set end of names to (name of e) as text
						end try
					end repeat
				end repeat
				key code 53
			end tell
		end tell
		set AppleScript's text item delimiters to " | "
		return names as text
	else if verb is "type" then
		tell application "System Events" to keystroke (item 2 of argv)
		return "typed"
	else if verb is "key" then
		set k to item 2 of argv
		tell application "System Events"
			if k is "return" then key code 36
			if k is "escape" then key code 53
			if k is "tab" then key code 48
		end tell
		return "key " & k
	else if verb is "texts" then
		set hits to {}
		tell application "System Events" to tell process (my procName())
			repeat with w from 1 to (count of windows)
				set allElems to entire contents of window w
				repeat with i from 1 to count of allElems
					set e to item i of allElems
					try
						if ((class of e) as text) is "static text" then
							set v to (value of e) as text
							if v contains (item 2 of argv) and v is not in hits then set end of hits to v
						end if
					end try
				end repeat
			end repeat
		end tell
		set AppleScript's text item delimiters to " || "
		return hits as text
	else if verb is "search" then
		tell application "System Events" to tell process (my procName())
			set allElems to entire contents of window 1
			repeat with i from 1 to count of allElems
				set e to item i of allElems
				try
					if ((class of e) as text) is "text field" and (subrole of e) is "AXSearchField" then
						set focused of e to true
						set value of e to (item 2 of argv)
						delay 0.3
						key code 36
						return "searched"
					end if
				end try
			end repeat
		end tell
		return "MISSING search field"
	else if verb is "gotofolder" then
		tell application "System Events"
			keystroke "g" using {command down, shift down}
			delay 0.8
			keystroke (item 2 of argv)
			delay 0.5
			key code 36
			delay 1.0
			key code 36
		end tell
		return "went to folder"
	else if verb is "appmenu" then
		tell application "System Events" to tell process (my procName())
			click menu item (item 3 of argv) of menu (item 2 of argv) of menu bar 1
		end tell
		return "chose " & (item 3 of argv)
	else if verb is "statusitem" then
		tell application "System Events" to tell process (my procName())
			set bar to menu bar 2
			click menu bar item 1 of bar
			delay 0.6
			set names to name of every menu item of menu 1 of menu bar item 1 of bar
			if (count of argv) > 1 then
				click menu item (item 2 of argv) of menu 1 of menu bar item 1 of bar
			else
				key code 53
			end if
			set AppleScript's text item delimiters to " | "
			return names as text
		end tell
	else if verb is "toolbar" then
		tell application "System Events" to tell process (my procName())
			repeat with w from 1 to (count of windows)
				try
					click button (item 2 of argv) of toolbar 1 of window w
					return "clicked " & (item 2 of argv)
				end try
			end repeat
		end tell
		return "MISSING toolbar button " & (item 2 of argv)
	else if verb is "list" then
		set seen to {}
		tell application "System Events" to tell process (my procName())
			repeat with w from 1 to (count of windows)
				set allElems to entire contents of window w
				repeat with i from 1 to count of allElems
					try
						set v to value of attribute "AXIdentifier" of (item i of allElems)
						if v is not missing value and v is not "" and v is not in seen then set end of seen to v
					end try
				end repeat
			end repeat
		end tell
		set AppleScript's text item delimiters to ", "
		return seen as text
	end if
end run
