#if canImport(WebKit)
import Foundation
import WebKit

/// The official application owns request encoding, pagination and selection of the
/// current enrollment. Only project list responses. Never read headers, request
/// bodies, reminder messages, question text or answer records.
enum ZHSCoursePage {
    enum List: String {
        case shared, flipped, work, exam, sharedWork, sharedExam
    }

    static let directory = URL(string: "https://onlineweb.zhihuishu.com/onlinestuh5")!
    static let flipped = "https://wenda.zhihuishu.com/stu/courseInfo/homeworkExam/"
    static let shared = "https://onlineexamh5new.zhihuishu.com/stuExamWeb.html"

    static let lists = #"""
    (() => {
      const paths = {
        'onlineweb.zhihuishu.com': {
          'onlineservice-api.zhihuishu.com/gateway/t/v1/student/course/share/queryShareCourseInfo':'shared',
          'hike-teaching-api.zhihuishu.com/gateway/t/v1/student/online/course/getCourseList':'flipped'
        },
        'wenda.zhihuishu.com': {
          'hiexam-server.zhihuishu.com/zhsathome/homeworkUser/List':'work',
          'hike-examstu.zhihuishu.com/zhsathome/examStu/List':'exam'
        },
        'onlineexamh5new.zhihuishu.com': {
          'studentexam-api.zhihuishu.com/studentExam/gateway/t/v1/student/getStudentHomework':'sharedWork',
          'taurusexam-api.zhihuishu.com/taurusExam/gateway/t/v1/student/getStudentFinalExam':'sharedExam'
        }
      }[location.host];
      if (!paths || location.protocol !== 'https:') return;
      const queues = Object.create(null);
      window.wfTakeList = key => queues[key]?.shift() ?? '';
      const str = v => v == null ? null : String(v);
      const num = v => v == null || v === '' ? null : Number(v);
      function project(key, root) {
        const d = root.rt;
        let list, total, next;
        if (key === 'shared') {
          if (+root.code !== 200) return;
          list = root.result.courseOpenDtos;
          total = num(root.result.totalCount);
        } else {
          if (+root.status !== 200) return;
          switch (key) {
            case 'flipped': list = d.pageList; total = num(d.totalCount); break;
            case 'work': case 'exam': list = d.list; total = num(d.rowCount); break;
            case 'sharedExam':
              list = d && !Array.isArray(d) && Object.keys(d).length === 0 ? [] : d;
              break;
            case 'sharedWork':
              if (+root.code === -1 || +root.code === -3) return;
              next = num(d.next);
              if (next == null) return;
              list = d.studentHomeworkList;
              if (next === -1 && list === undefined && Object.keys(d).length === 1) list = [];
              break;
          }
        }
        if (!Array.isArray(list)) return;
        const rows = list.map(r => {
          const course = str(r.courseId);
          if (key === 'shared' || key === 'flipped')
            return {course, name:r.courseName, recruit:str(r.recruitId)};
          if (key === 'work' || key === 'exam')
            return {course, id:str(r.homeworkId), name:r.title, start:str(r.startTime), end:str(r.endTime),
                    status:num(r.status), closed:num(r.isEndSubmit), ended:num(r.examDateStatus),
                    late:num(r.isHomeworkDelay), duration:num(r.examDuration)};
          return {course, id:str(r.id ?? r.examId), name:r.examName, start:str(r.startTime),
                  end:str(r.endDate), duration:num(r.limitTime)};
        });
        return JSON.stringify({rows,total,next});
      }
      const send = XMLHttpRequest.prototype.send;
      function loaded() {
        if (!this.responseURL) return;
        const url = new URL(this.responseURL);
        const key = paths[url.host + url.pathname];
        if (!key || url.protocol !== 'https:') return;
        const queue = queues[key] ??= [];
        try {
          const response = this.responseType === 'json' ? this.response : JSON.parse(this.responseText);
          queue.push(this.status === 200 && project(key,response) || 'invalid');
        } catch { queue.push('invalid'); }
      }
      XMLHttpRequest.prototype.send = function(...args) {
        this.addEventListener('load',loaded,{once:true});
        return send.apply(this,args);
      };
    })();
    """#

    static let openShared = #"""
    const links = [...document.querySelectorAll('a[href*="qah5.zhihuishu.com"],a[href*="stuLearnReport"]')];
    const link = links.find(a => new URL(a.href).href.match(/[?&]recruitId=([0-9]+)/)?.[1] === batch);
    for(let node = link; node && node !== document.body; node = node.parentElement) {
      const buttons = [...node.querySelectorAll('li')].filter(el => el.textContent.trim() === '作业考试');
      if (buttons.length === 1) { buttons[0].click(); return true; }
      if (buttons.length > 1) return false;
    }
    return false;
    """#

    static let advance = #"""
    const visible = el => el.getClientRects().length > 0;
    const find = (selector, label) => [...document.querySelectorAll(selector)]
      .find(el => visible(el) && el.innerText.trim() === label);
    if (action === 'examTab') {
      const tab = find('[role=tab],.ant-tabs-tab','考试');
      if (!tab) return false;
      tab.click(); return true;
    }
    if (action === 'exam' || action === 'work') {
      const button = [...document.querySelectorAll('.ant-pagination-next:not(.ant-pagination-disabled)')].find(visible);
      if (!button) return false;
      button.click(); return true;
    }
    if (action === 'sharedWork') {
      window.scrollTo(0,document.documentElement.scrollHeight);
      return true;
    }
    const label = action === 'shared' ? '共享课' : '翻转课';
    const sections = [...document.querySelectorAll('div,section')].filter(el => {
      if (!visible(el) || !el.innerText.trim().startsWith(label)) return false;
      return [...el.querySelectorAll('span')].some(s => visible(s) && s.innerText.trim() === '查看更多');
    });
    const section = sections[sections.length - 1];
    if (!section) return false;
    const more = [...section.querySelectorAll('span')].find(s => visible(s) && s.innerText.trim() === '查看更多');
    more.click(); return true;
    """#
}
#endif
