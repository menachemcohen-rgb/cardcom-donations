// ATA-16 (N128) one-off migration. Run as an admin (Execute Anonymous).
// 1) Dry run: lists the Active pledges, number of declined charges and amount; changes nothing.
System.debug(LoggingLevel.ERROR, OutstandingBackfill.run(true));
// 2) After approval, comment out line 3 and uncomment the next line:
// System.debug(LoggingLevel.ERROR, OutstandingBackfill.run(false));
