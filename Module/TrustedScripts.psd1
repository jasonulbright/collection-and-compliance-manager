# Pinned SHA-256 values of the catalog scripts that ship with this tool.
# A catalog builder or creator script runs only when its text matches the value here or when it has a valid
# Authenticode signature. The key is the path from the folder of the tool, with forward slashes. The value is the hash
# that Get-CcmScriptHash returns (CRLF counts as LF). After a change to a script, run tools\Update-TrustedScripts.ps1.
# This file is read from the tool folder only, never from the catalog folder.
@{
    'Catalog/CVE-Remediation/SpecExec-Mitigations/New-SpecExecBaseline.ps1' = 'D49A943709B62EC20761ADD7AA5CC006864FFEB2A032BBCC0B4BFDB851B0A992'
    'Catalog/Compliance/Autorun-Disable/New-AutorunDisableBaseline.ps1' = '10825BF0A699871C453099C83B00423E3BD477B618421500432487E8BD52B807'
    'Catalog/Compliance/Installer-Elevated-Disable/New-NoElevatedInstallBaseline.ps1' = 'B019E8614EBD5101A51DA3647E7ECAB98918AE2081F7B4FAD7A387CBE13E7050'
    'Catalog/Compliance/PowerShell-ScriptBlock-Logging/New-ScriptBlockLoggingBaseline.ps1' = 'F058E5393DA4661E4354BC5BC6CBF1DC9DFB074D18E60EC92F7CC27793FDBDCB'
    'Catalog/Compliance/RDP-NLA-Encryption/New-RDPHardeningBaseline.ps1' = '3C99D00E614449924AA85D8942C27772040A8742330F585CE3CF4C4E6C158B21'
    'Catalog/Compliance/SMBv1-Disable/New-SMBv1DisableBaseline.ps1' = '2CAA266A24B5FB7689784D58F7AFFA6F9268917034F36A8CB7C1F49373D33093'
    'Catalog/Compliance/TLS-Legacy-Disable/New-TLSLegacyDisableBaseline.ps1' = '97D4346ED1F1833F17C491CE434BE14B7B2C20EE721F4A6200E61698293104E1'
    'Catalog/Compliance/UAC-Remote-Restriction/New-UACRemoteRestrictionBaseline.ps1' = 'FE2DBEE5DC4910804CFF83CC573D3A50FF1D252BB610816A2E8AB68977B40EE8'
    'Catalog/Configuration/Acrobat-AllToolsPane-Fix/New-AcrobatAllToolsPaneFixBaseline.ps1' = 'BC9399D4472F084E3BB0CB4EEC7FD2AE35386D83FF98A21F51238B05B5E27342'
    'Catalog/Configuration/DeliveryOptimization-DownloadMode/New-DODownloadModeBaseline.ps1' = '7736F505CD79BA4DF3E520162100ED444FB2DAE1CB001ECD79AE6037F2036868'
    'Catalog/Hardening/Anonymous-Enumeration-Restrict/New-AnonymousEnumerationBaseline.ps1' = 'A8CD2B5CBF9065EF96105973144AF5B70156B6DD5A876C981E77AC341E2563EE'
    'Catalog/Hardening/LLMNR-Disable/New-LLMNRDisableBaseline.ps1' = '1D9B6B2F9D666624382C72F775CF3FE63390EDCDC5CF3CF621B1B1199F5716E2'
    'Catalog/Hardening/LSA-Protection/New-LSAProtectionBaseline.ps1' = '6270A1023F26D1FF54A902F77F215225255689078338941F644FB42D6F5FD65C'
    'Catalog/Hardening/NTLM-Hardening/New-NTLMHardeningBaseline.ps1' = 'C6F247F74A9E14D6C17463DD260B356111AB8D037EBE8A9B719D92B970FAD456'
    'Catalog/Hardening/SMB-Signing-Require/New-SMBSigningBaseline.ps1' = '8B4D6D2EB392BC8D5EC6DB2E64C0B5F842AB105426EACF2C8D2EE056AEE4E7F6'
    'Catalog/Hardening/WDigest-Disable/New-WDigestDisableBaseline.ps1' = '5462E9E78D878B45DE8D015DE2D323FF6426D38DF825C14D4C5744C0DC208444'
}
