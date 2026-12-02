JOB APPLICATION TRACKER - VERSION 0.3

Requirements
- Windows 10/11
- Windows PowerShell 5.1
- PSSQLite PowerShell module
- ImportExcel module (optional; only needed for Excel export)

Install modules (run once in Windows PowerShell):
Install-Module PSSQLite -Scope CurrentUser
Install-Module ImportExcel -Scope CurrentUser

SingleFile import workflow
1. Start SuiviCandidatures.ps1.
2. The application creates a folder named JobApplicationTracker inside your Windows Downloads folder.
   The application displays the exact folder path in the saved-page import window.
3. Open the job posting in your normal Chrome profile and make sure you are signed in if the website requires it.
4. Use the SingleFile extension to save the complete page as an HTML file into:
   Downloads\JobApplicationTracker
   (If Windows uses a redirected Downloads folder, use the exact path displayed by the application.)
5. In the application, click Import saved page.
6. Select the HTML file. The file picker opens in the dedicated folder by default.
7. If the original URL is not detected automatically, paste it into the optional Original URL field.
8. Click Import and save.

The saved HTML file is not deleted or moved by the application.
The application does not read Chrome passwords, cookies, or browser profile data.
The original job description is stored in the local SQLite database.

Database and exports
- Database: Database\candidatures.db (next to the script)
- Excel exports: Exports (next to the script)
- Saved web pages: Windows Downloads\JobApplicationTracker

Compatibility note
This release has been statically reviewed and its embedded XAML has been checked for well-formed XML.
It has NOT been runtime-tested on Windows in this environment. Please test with one sample job posting first.
