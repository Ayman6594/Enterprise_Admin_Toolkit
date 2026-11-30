@{
    Severity     = @('Error', 'Warning')
    ExcludeRules = @(
        # Interactive tool: the console menu and the Tools scripts talk to a person on purpose.
        'PSAvoidUsingWriteHost'
        # The files are saved without a byte-order mark on purpose for some outputs, and read as ASCII elsewhere.
        'PSUseBOMForUnicodeEncodedFile'
    )
}
