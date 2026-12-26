# -*- coding: utf-8 -*-
"""Сокращённая версия статьи (до ~4 стр.) с одним рисунком."""
import os
import zipfile
from io import BytesIO
from docx import Document
from docx.shared import Pt, Cm
from docx.enum.text import WD_ALIGN_PARAGRAPH
from docx.enum.table import WD_TABLE_ALIGNMENT
from docx.oxml.ns import qn

OUT_DIR = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(OUT_DIR, 'Новые_направления_научной_мысли_Секция5_Кривошеев_М.В..docx')


def set_run_font(run, size=14, bold=False, italic=False):
    run.font.name = 'Times New Roman'
    run.font.size = Pt(size)
    run.font.bold = bold
    run.font.italic = italic
    rpr = run._element.get_or_add_rPr()
    rfonts = rpr.get_or_add_rFonts()
    rfonts.set(qn('w:ascii'), 'Times New Roman')
    rfonts.set(qn('w:hAnsi'), 'Times New Roman')
    rfonts.set(qn('w:cs'), 'Times New Roman')


def configure_normal(doc, size=14):
    style = doc.styles['Normal']
    style.font.name = 'Times New Roman'
    style.font.size = Pt(size)
    rpr = style.element.get_or_add_rPr()
    rfonts = rpr.get_or_add_rFonts()
    rfonts.set(qn('w:ascii'), 'Times New Roman')
    rfonts.set(qn('w:hAnsi'), 'Times New Roman')
    rfonts.set(qn('w:cs'), 'Times New Roman')
    pf = style.paragraph_format
    pf.space_before = Pt(0)
    pf.space_after = Pt(0)


def set_margins(doc, top=2, right=2, left=2, bottom=3):
    for section in doc.sections:
        section.top_margin = Cm(top)
        section.right_margin = Cm(right)
        section.left_margin = Cm(left)
        section.bottom_margin = Cm(bottom)


def add_para(doc, text, align=WD_ALIGN_PARAGRAPH.JUSTIFY, indent=True,
             size=14, bold=False, italic=False):
    p = doc.add_paragraph()
    p.alignment = align
    pf = p.paragraph_format
    pf.line_spacing = 1.0
    pf.space_before = Pt(0)
    pf.space_after = Pt(0)
    if indent:
        pf.first_line_indent = Cm(1.25)
    run = p.add_run(text)
    set_run_font(run, size=size, bold=bold, italic=italic)
    return p


def add_blank(doc, count=1):
    for _ in range(count):
        p = doc.add_paragraph()
        p.paragraph_format.line_spacing = 1.0
        p.paragraph_format.space_before = Pt(0)
        p.paragraph_format.space_after = Pt(0)


def add_table(doc, headers, rows):
    table = doc.add_table(rows=1, cols=len(headers))
    table.style = 'Table Grid'
    table.alignment = WD_TABLE_ALIGNMENT.CENTER
    hdr = table.rows[0].cells
    for i, htext in enumerate(headers):
        hdr[i].text = ''
        run = hdr[i].paragraphs[0].add_run(htext)
        set_run_font(run, size=12)
        hdr[i].paragraphs[0].alignment = WD_ALIGN_PARAGRAPH.CENTER
    for row in rows:
        cells = table.add_row().cells
        for i, ctext in enumerate(row):
            cells[i].text = ''
            run = cells[i].paragraphs[0].add_run(ctext)
            set_run_font(run, size=12)
            cells[i].paragraphs[0].alignment = WD_ALIGN_PARAGRAPH.LEFT
    return table


# Извлечь image2.png (схема связи шлюза с сервисами) из исходника
with zipfile.ZipFile(SRC) as z:
    image_bytes = z.read('word/media/image2.png')


def build():
    doc = Document()
    configure_normal(doc, 14)
    set_margins(doc, top=2, right=2, left=2, bottom=3)

    # Шапка
    p = doc.add_paragraph(); p.alignment = WD_ALIGN_PARAGRAPH.RIGHT
    p.paragraph_format.line_spacing = 1.0
    r = p.add_run('Кривошеев М.В.')
    set_run_font(r, size=14, bold=True, italic=True)

    p = doc.add_paragraph(); p.alignment = WD_ALIGN_PARAGRAPH.RIGHT
    p.paragraph_format.line_spacing = 1.0
    r = p.add_run('магистрант 1 года обучения, группа ПИ-811, направление подготовки '
                  '09.04.03 Прикладная информатика, магистерская программа 09.04.03.03 '
                  'Машинное обучение и технологии больших данных')
    set_run_font(r, size=14)

    p = doc.add_paragraph(); p.alignment = WD_ALIGN_PARAGRAPH.RIGHT
    p.paragraph_format.line_spacing = 1.0
    r = p.add_run('Ростовский государственный экономический университет (РИНХ).')
    set_run_font(r, size=14)

    add_blank(doc, 1)

    p = doc.add_paragraph(); p.alignment = WD_ALIGN_PARAGRAPH.RIGHT
    p.paragraph_format.line_spacing = 1.0
    r = p.add_run('Научный руководитель: профессор Долженко А.И.')
    set_run_font(r, size=14)

    p = doc.add_paragraph(); p.alignment = WD_ALIGN_PARAGRAPH.RIGHT
    p.paragraph_format.line_spacing = 1.0
    r = p.add_run('Ростовский государственный экономический университет (РИНХ)')
    set_run_font(r, size=14)

    add_blank(doc, 1)

    # Название
    add_para(doc, 'ПРОЕКТИРОВАНИЕ И ОБЕСПЕЧЕНИЕ БЕЗОПАСНОСТИ МИКРОСЕРВИСНОЙ '
                 'ИНТЕЛЛЕКТУАЛЬНОЙ ПЛАТФОРМЫ АВТОМАТИЗАЦИИ МАРКЕТИНГОВОЙ ДЕЯТЕЛЬНОСТИ',
             align=WD_ALIGN_PARAGRAPH.CENTER, indent=False, bold=True)

    add_blank(doc, 1)

    # Аннотация и ключевые слова
    add_para(doc,
             'Аннотация: в статье рассмотрены вопросы проектирования и обеспечения '
             'информационной безопасности микросервисной интеллектуальной платформы '
             'автоматизации SMM-деятельности субъектов малого и микро бизнеса. Описана архитектура '
             'системы, включающая API-шлюз, набор предметных сервисов и контур генеративного '
             'искусственного интеллекта. Раскрыты механизмы токенной аутентификации, ролевого '
             'разграничения доступа, ограничения интенсивности запросов и аудита '
             'административных действий, а также защита межсервисного взаимодействия.',
             indent=False)

    add_para(doc,
             'Ключевые слова: микросервисная архитектура, информационная безопасность, '
             'генеративный искусственный интеллект, аутентификация, разграничение доступа, '
             'автоматизация маркетинга.',
             indent=False)

    add_blank(doc, 1)

    # --- Тело (сокращённое) ---
    body_before = [
        'Цифровая трансформация экономики сопровождается устойчивым ростом спроса субъектов '
        'малого и среднего предпринимательства на инструменты автоматизации маркетинговой '
        'деятельности. Ведение сообществ в социальных сетях требует регулярного производства '
        'качественного контента, что для небольших компаний сопряжено с дефицитом '
        'квалифицированных специалистов и ограниченным бюджетом [6]. Развитие технологий '
        'генеративного искусственного интеллекта создаёт предпосылки для автоматизации '
        'значительной части SMM-процессов — от анализа бизнеса и формирования контент-плана до '
        'генерации текстовых и графических материалов [8].',

        'Целью настоящей работы является описание подходов к проектированию и обеспечению '
        'безопасности микросервисной интеллектуальной платформы автоматизации маркетинговой '
        'деятельности на примере разрабатываемой системы UCust.',

        'Архитектурной основой системы является микросервисный подход, обеспечивающий независимое '
        'развёртывание, масштабирование и обновление функциональных модулей, а также локализацию '
        'сбоев в пределах отдельного сервиса [4; 5; 7]. Единой точкой входа для клиентских '
        'приложений служит API-шлюз, построенный на реактивном стеке Spring Cloud Gateway: он '
        'маршрутизирует запросы к предметным сервисам, выполняет предварительную проверку прав '
        'доступа на основе токенов и транслирует служебные заголовки с идентификатором и ролями '
        'пользователя во внутренние сервисы. Связь шлюза с сервисами представлена на рисунке 1, '
        'а состав сервисов платформы и их назначение — в таблице 1.',
    ]
    for para in body_before:
        add_para(doc, para)

    # Рисунок 1 (единственный)
    p = doc.add_paragraph()
    p.alignment = WD_ALIGN_PARAGRAPH.CENTER
    p.paragraph_format.line_spacing = 1.0
    p.paragraph_format.space_before = Pt(6)
    p.paragraph_format.space_after = Pt(0)
    run = p.add_run()
    run.add_picture(BytesIO(image_bytes), width=Cm(12))
    add_para(doc, 'Рисунок 1 – Связь API-шлюза с сервисами',
             align=WD_ALIGN_PARAGRAPH.CENTER, indent=False)

    add_blank(doc, 1)

    # Таблица 1
    add_para(doc, 'Таблица 1 – Состав сервисов платформы',
             align=WD_ALIGN_PARAGRAPH.LEFT, indent=False, bold=True)
    add_table(doc,
              ['Сервис', 'Назначение'],
              [
                  ['Сервис безопасности', 'Аутентификация, выдача и проверка токенов доступа, '
                   'регистрация пользователей'],
                  ['Сервис пользователей', 'Хранение профилей и аватаров пользователей'],
                  ['Сервис бизнеса', 'Управление проектами, брендами и их медиаматериалами'],
                  ['Сервис генеративной оркестрации', 'Взаимодействие с контуром генеративного '
                   'искусственного интеллекта, генерация контента'],
                  ['Сервис биллинга', 'Учёт тарифов, квот и расчёт лимитов использования'],
                  ['Сервис контента', 'Публикация общедоступного контента сайта и документов'],
                  ['Сервис аудита', 'Журналирование действий сотрудников в системе'],
                  ['Сервис уведомлений', 'Отправка электронных писем'],
                  ['Сервис интеграции с социальными сетями', 'Подключение аккаунтов социальных '
                   'сетей, верификация каналов и автоматическая публикация контента'],
              ])
    add_blank(doc, 1)

    body_after = [
        'Асинхронное взаимодействие между сервисами организовано через брокер сообщений RabbitMQ '
        'с топикальным обменом. Применение очередей позволяет развязать сервисы по времени '
        'выполнения: отправка уведомлений, перенос профиля при регистрации и каскадное удаление '
        'данных проекта выполняются без блокирования инициирующей операции; доставка сообщений '
        'осуществляется в формате JSON. Структурированные данные хранятся в реляционной СУБД '
        'PostgreSQL, медиафайлы — в объектном хранилище MinIO. Контур генеративного искусственного '
        'интеллекта развёрнут на отдельном сервере и взаимодействует с платформой через единый '
        'шлюз оркестратора, а векторное хранилище для дополненной генерации размещено на стороне '
        'ИИ-контура [9].',

        'Безопасность платформы реализуется на основе многоуровневой модели, охватывающей '
        'аутентификацию, авторизацию, защиту межсервисного взаимодействия и аудит. Аутентификация '
        'пользователей построена на токенах JWT, содержащих идентификатор субъекта, его роли и '
        'дополнительные атрибуты; наряду с парольным входом поддерживается федеративная '
        'аутентификация по протоколу OAuth 2.0. К учётным данным предъявляются требования политики '
        'пароля, а для противодействия подбору учётных данных применяется ограничение интенсивности '
        'запросов на основе библиотеки Bucket4j.',

        'Авторизация осуществляется на основе ролевой модели разграничения доступа. Действия '
        'администраторов фиксируются сервисом аудита, записывающим сведения о субъекте, действии, '
        'объекте и времени события идемпотентно по идентификатору события. Принцип наименьших '
        'привилегий реализуется выдачей пользователю с ограничительными мерами токена с суженной '
        'областью действия, пропускаемого лишь к точкам подачи апелляции, что соответствует '
        'требованиям к защите информации [2; 3]. Межсервисное взаимодействие защищается общим '
        'внутренним секретом, а при импорте файлов из внешних источников выполняется проверка '
        'адресов на принадлежность частным диапазонам, противодействующая атакам SSRF.',

        'Подсистема генеративной оркестрации взаимодействует с контуром искусственного интеллекта '
        'по синхронному и асинхронному сценариям; в последнем случае результат доставляется '
        'обратным вызовом, подлинность которого подтверждается общим внутренним секретом. Во '
        'внешний контур отправляется только обезличенная информация о бренде, а расширение '
        'контекста генерации выполняется за счёт индексации брендовых материалов в векторное '
        'хранилище с последующим поиском релевантных фрагментов [9].',

        'Таким образом, предложенная микросервисная архитектура обеспечивает независимое '
        'масштабирование модулей, отказоустойчивость и возможность поэтапного развития платформы. '
        'Многоуровневая модель безопасности, включающая токенную аутентификацию, ролевое '
        'разграничение доступа, ограничение интенсивности запросов, защиту межсервисного '
        'взаимодействия и аудит административных действий, позволяет использовать платформу для '
        'обработки персональных данных в соответствии с требованиями действующего законодательства '
        '[1; 2].',
    ]
    for para in body_after:
        add_para(doc, para)

    add_blank(doc, 1)

    add_para(doc, 'Библиографический список', align=WD_ALIGN_PARAGRAPH.LEFT, indent=False)

    references = [
        '1. Об информации, информационных технологиях и о защите информации: Федеральный закон '
        'от 27.07.2006 № 149-ФЗ // Собрание законодательства РФ. - 2006. - № 31. - Ст. 3448.',
        '2. О персональных данных: Федеральный закон от 27.07.2006 № 152-ФЗ (с изм. и доп.) '
        '[Электронный ресурс]. - URL: https://www.consultant.ru/document/cons_doc_LAW_61801/ '
        '(дата обращения: 30.10.2026).',
        '3. ГОСТ Р 56545-2015. Защита информации. Уязвимости информационных систем. Классификация '
        'и описание уязвимостей. - М.: Стандартинформ, 2015. - 15 с.',
        '4. Ньюмен, С. Создание микросервисов / С. Ньюмен. - СПб.: Питер, 2023. - 624 с.',
        '5. Ричардсон, К. Микросервисы. Паттерны разработки и рефакторинга / К. Ричардсон. - '
        'СПб.: Питер, 2019. - 544 с.',
        '6. Добрынин, А.П. Цифровая экономика - различные пути к эффективному применению '
        'технологий / А.П. Добрынин [и др.] // International Journal of Open Information '
        'Technologies. - 2016. - Т. 4, № 4. - С. 4–11.',
        '7. Фаулер, М. Микросервисы: определение и характеристики / М. Фаулер, Дж. Льюис '
        '[Электронный ресурс]. - URL: https://martinfowler.com/articles/microservices.html '
        '(дата обращения: 30.10.2026).',
        '8. Vaswani, A. Attention is all you need / A. Vaswani [et al.] // Advances in Neural '
        'Information Processing Systems. - 2017. - Vol. 30. - Pp. 5998–6008.',
        '9. Lewis, P. Retrieval-Augmented Generation for Knowledge-Intensive NLP Tasks / '
        'P. Lewis [et al.] // Advances in Neural Information Processing Systems. - 2020. - Vol. 33.',
    ]
    for ref in references:
        add_para(doc, ref, align=WD_ALIGN_PARAGRAPH.LEFT, indent=False)

    out = os.path.join(OUT_DIR, 'Новые_направления_научной_мысли_Секция5_Кривошеев_М.В._сокращено.docx')
    doc.save(out)
    return out


if __name__ == '__main__':
    print('Создано:', build())
