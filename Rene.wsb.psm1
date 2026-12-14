# vim: foldmethod=marker foldmarker={{{,}}}

function start-wsb {
 #
 # start-wsb creates a .wsb file in the temp directory whose
 # content is controlled by this function's parameters and
 # then launches the sandbox.
 #
  [cmdletBinding()]
   param(
       [int   ] $memoryInMB = $null,

     # Features that are enabled by default
       [switch] $disableVGpu,
       [switch] $disableNetworking,
       [switch] $disableAudioInput,
       [switch] $disableClipboardRedirection,

     # Features that are disabled by default
       [switch] $enableVideoInput,
       [switch] $enableProtectedClient,
       [switch] $enablePrinterRedirection,

       [switch] $withNotepad,                 # if enabled, logonCommand has no effect
       [switch] $disableSmartAppControl,
       [switch] $unrestrictedExecutionPolicy,
       [switch] $overrideDns,
       [string] $logonCommand                 = $null,
       [string] $visiblePsCommand             = $null,
       [string] $psScript                     = $null,

       [array ] $mappedFolders                = @(),

       [switch] $keepWsb
   )

 #
 # The WindowsSandbox.exe process might be running even when
 # no sandbox is active. Therefore checking for
 # WindowsSandboxClient.exe
 #
   $runningSandbox = get-process -name WindowsSandboxClient -errorAction silentlyContinue

   if ($runningSandbox) {
      write-host 'Windows Sandbox is already running.' -foregroundColor red
      return
   }

  [xml] $xml = '<Configuration></Configuration>'

   function add-config {
       param(
           [System.Xml.XmlElement] $Parent,
           [string               ] $ElementName,
           [string               ] $Value
       )
       if ($Value) {
           $newElement = $xml.CreateElement($ElementName)
           $newElement.InnerText = $Value
           $Parent.AppendChild($newElement) | out-null
       }
   }

 # Use DocumentElement to avoid the string conversion issue
   $root = $xml.DocumentElement

   if ($psBoundParameters.ContainsKey('memoryInMB')) { add-config $root 'MemoryInMB' $memoryInMB }

   if ($disableVGpu                ) { add-config $root 'VGpu'                 'Disable' }
   if ($disableNetworking          ) { add-config $root 'Netorking'            'Disable' }
   if ($disableAudioInput          ) { add-config $root 'AudioInput'           'Disable' }
   if ($disableClipboardRedirection) { add-config $root 'ClipboardRedirection' 'Disable' }
   if ($enableVideoInput           ) { add-config $root 'VideoInput'           'Enable'  }
   if ($enableProtectedClient      ) { add-config $root 'ProtectedClient'      'Enable'  }
   if ($enablePrinterRedirection   ) { add-config $root 'PrinterRedirection'   'Enable'  }

   $logonCommands = @()

   if ($disableSmartAppControl) { # {{{
    #
    # https://github.com/microsoft/Windows-Sandbox/issues/68#issuecomment-2684473932
    #
      $logonCommands += 'set-itemProperty HKLM:\SYSTEM\CurrentControlSet\Control\CI\Policy VerifiedAndReputablePolicyState 0'
      $logonCommands += '$null = ciTool.exe -r --json'
   } # }}}

   if ($unrestrictedExecutionPolicy) { # {{{
      $logonCommands += 'set-executionPolicy unrestricted'
   } # }}}

   if ($overrideDns) { # {{{
      $logonCommands += 'ipconfig /flushdns'
      $logonCommands += 'netsh interface ip set dnsservers "Ethernet" static 1.1.1.1'
   } # }}}

   if ($withNotepad) { # {{{
   #
   # -withNotepad maps the host System32 folder into the
   # sandbox and copies the host's notepad.exe to the sandbox's
   # System32 directory.
   #
      $mappedFolders = @($mappedFolders) + @(
         @{
            hostFolder    = 'C:\Windows\System32'
            sandboxFolder = 'C:\host\Windows\System32'
            readOnly      = $true
         }
      )

     $logonCommands += 'copy-item C:\host\Windows\System32\notepad.exe C:\Windows\System32\notepad.exe'

#    $encodedCopyScript = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($psCmd))
#    $cmd               = "powershell.exe -noLogo -executionPolicy unrestricted -encodedCommand $encodedCopyScript"

   } # }}}

   if ($psScript) { # {{{
    #
    # Somewhat convoluted addition of the new folder because
    # mappedfolder is declared with [array] which makes it
    # fixed size
    #
       $psScript_ = resolve-path $psScript
       $mappedFolders = @($mappedFolders) + @(
         @{ hostFolder    = split-path $psScript_
            sandboxFolder ='c:\scriptDir'
            readOnly      = $true
          }
      )

    #
    # executionPolicy is set to prevent
    #    File C:\scriptDir\...ps1 cannot be loaded because running scripts is disabled on this system.
    #
    # $cmd = "cmd /c `"start powershell.exe -noLogo -noExit -executionPolicy unrestricted -file c:/scriptDir/$(split-path $psScript_ -leaf)`""
      $logonCommands += "c:/scriptDir/$(split-path $psScript_ -leaf)"
   } # }}}
   elseif ($visiblePsCommand) { # {{{
   #  $cmd = $visiblePsCommand -replace '"', '\"'

    #
    # If cmd is a cmdlet (such as get-date), the -executionPolicy parameter is not needed.
    # It is needed however, if cmd is the path of a script.
    #
    # $cmd = "cmd /c `"start powershell.exe -noLogo -noExit -executionPolicy unrestricted -command $cmd`""
      $logonCommands += $visiblePsCommand
   } # }}}

   if ($mappedFolders.count -gt 0) { # {{{
    # MappedFolders
      $mappedFoldersElem = $xml.CreateElement('MappedFolders')

      foreach ($folder in $mappedFolders) {
         $mf = $xml.CreateElement('MappedFolder')

         add-config $mf 'HostFolder' $folder.HostFolder

         if ($folder.SandboxFolder) {
             add-config $mf 'SandboxFolder' $folder.SandboxFolder
         }

         $readOnlyVal = if ($folder.ReadOnly) { 'true' } else { 'false' }
         add-config $mf 'ReadOnly' $readOnlyVal

         $mappedFoldersElem.AppendChild($mf) | Out-Null
      }
      $root.AppendChild($mappedFoldersElem) | Out-Null
   } # }}}

   if ($logonCommands) { # {{{

    # $logonCommands overwrites $logonCommand!

      $logonCommands_ = $logonCommands -join ';'
      write-verbose "logonCommands_ = $logonCommands_"
      $encodedCommands = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($logonCommands_))

      $logonCommand = "powershell -c start-process powershell -argumentList '-noLogo', '-noExit', '-executionPolicy', 'unrestricted', '-encodedCommand','$encodedCommands'"

   } # }}}

   if ($logonCommand) { # {{{

      write-verbose "logonCommand = $logonCommand"

      $logonElem = $xml.CreateElement('LogonCommand')
      $cmdElem   = $xml.CreateElement('Command')
      $cmdElem.InnerText = $logonCommand

      $null = $logonElem.AppendChild($cmdElem)
      $null = $root.AppendChild($logonElem)

   } # }}}

   $wsbContent = $xml.OuterXml

 # Show the generated mappings and logon command when verbose output is enabled.
   write-verbose "Windows Sandbox configuration: $wsbContent"

 # Create temporary .wsb file and launch sandbox
   $tempWsbPath = join-path $env:temp "sandbox_$(get-date -format 'yyyyMMdd_HHmmss').wsb"

   $wsbContent | out-file -filePath $tempWsbPath -encoding UTF8 -force
   write-host "Created temporary config: $tempWsbPath" -foregroundColor Green

   write-host "Starting Windows Sandbox..." -foregroundColor Cyan
   invoke-item -literalPath $tempWsbPath

   if (! $keepWsb ) { # {{{
    # Remove wsb file
      start-sleep -seconds 4
      write-host "Deleting temporary .wsb file..." -foregroundColor Yellow
      remove-item -path $tempWsbPath -force -errorAction stop
      write-host "Temporary .wsb file deleted successfully." -foregroundColor green
   } # }}}
}
