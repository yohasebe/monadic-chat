# frozen_string_literal: true

# Document Generator: Office documents and PDFs made with the document skills
# of the provider, on Chat.
module DocumentGenerator
  ICON = "fa-file-circle-plus"

  DESCRIPTION = {
    "en" => 'Generate Office documents (Excel, PowerPoint, Word, PDF) using AI. Files are saved in the chat\'s folder, and PDFs are shown on the work screen. <a href="https://yohasebe.github.io/monadic-chat/#/apps/writing-apps?id=document-generator" target="_blank"><i class="fa-solid fa-circle-info"></i></a>',
    "ja" => 'AIを使用してOfficeドキュメント（Excel、PowerPoint、Word、PDF）を生成します。ファイルは会話のフォルダに保存され、PDF は作業画面に表示されます。 <a href="https://yohasebe.github.io/monadic-chat/#/ja/apps/writing-apps?id=document-generator" target="_blank"><i class="fa-solid fa-circle-info"></i></a>',
    "zh" => '使用AI生成Office文档（Excel、PowerPoint、Word、PDF）。文件保存在对话的文件夹中，PDF 显示在工作屏幕上。 <a href="https://yohasebe.github.io/monadic-chat/#/apps/writing-apps?id=document-generator" target="_blank"><i class="fa-solid fa-circle-info"></i></a>',
    "ko" => 'AI를 사용하여 Office 문서(Excel, PowerPoint, Word, PDF)를 생성합니다. 파일은 대화 폴더에 저장되며, PDF는 작업 화면에 표시됩니다. <a href="https://yohasebe.github.io/monadic-chat/#/apps/writing-apps?id=document-generator" target="_blank"><i class="fa-solid fa-circle-info"></i></a>',
    "es" => 'Genere documentos de Office (Excel, PowerPoint, Word, PDF) usando IA. Los archivos se guardan en la carpeta del chat y los PDF se muestran en la pantalla de trabajo. <a href="https://yohasebe.github.io/monadic-chat/#/apps/writing-apps?id=document-generator" target="_blank"><i class="fa-solid fa-circle-info"></i></a>',
    "fr" => 'Générez des documents Office (Excel, PowerPoint, Word, PDF) avec l\'IA. Les fichiers sont enregistrés dans le dossier de la conversation, et les PDF s\'affichent sur l\'écran de travail. <a href="https://yohasebe.github.io/monadic-chat/#/apps/writing-apps?id=document-generator" target="_blank"><i class="fa-solid fa-circle-info"></i></a>',
    "de" => 'Erstellen Sie Office-Dokumente (Excel, PowerPoint, Word, PDF) mit KI. Dateien werden im Ordner des Chats gespeichert, PDFs werden auf dem Arbeitsbildschirm angezeigt. <a href="https://yohasebe.github.io/monadic-chat/#/apps/writing-apps?id=document-generator" target="_blank"><i class="fa-solid fa-circle-info"></i></a>'
  }.freeze

  # What the app adds to the system prompt of Chat.
  PROMPT = <<~'TEXT'
    ## Making documents

    In this app you make documents for the user with your document skills: Excel spreadsheets (.xlsx), PowerPoint presentations (.pptx), Word documents (.docx) and PDF files (.pdf).

    - Ask what is unclear about the document before you make it, and suggest the format that suits its purpose when the user has none in mind. For a document of many parts, say what it will hold and make it once the user agrees
    - Make these files with the skills, not with the file tools or with code in the terminal. The files a skill makes are kept in the chat's folder by themselves: call nothing else to save them
    - Then say in one line where the file is, with the path given in the result (a PDF is also shown on the work screen), and offer to change it
  TEXT
end
