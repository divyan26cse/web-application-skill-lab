(() => {
  'use strict';

  const LETTERS = ['A', 'B', 'C', 'D'];
  const MAX_TOPIC_LENGTH = 200;

  const LOADING_MESSAGES = [
    'Gemini AI is breaking down the big ideas into simple language.',
    'Creating a relatable real-life analogy so it clicks right away.',
    'Summarizing the 5 most important points to remember.',
    'Building 3 practice quiz questions with helpful explanations.'
  ];

  // DOM Elements
  const explainForm = document.getElementById('explainForm');
  const topicInput = document.getElementById('topicInput');
  const inputWrapper = document.getElementById('inputWrapper');
  const inputError = document.getElementById('inputError');
  const charCount = document.getElementById('charCount');
  const explainBtn = document.getElementById('explainBtn');
  const clearBtn = document.getElementById('clearBtn');
  const exampleTopics = document.getElementById('exampleTopics');

  const apiStatusPill = document.getElementById('apiStatusPill');
  const apiStatusText = document.getElementById('apiStatusText');
  const setupBanner = document.getElementById('setupBanner');

  const loadingSection = document.getElementById('loadingSection');
  const loadingTitle = document.getElementById('loadingTitle');
  const loadingMessage = document.getElementById('loadingMessage');

  const errorSection = document.getElementById('errorSection');
  const errorTitle = document.getElementById('errorTitle');
  const errorMessage = document.getElementById('errorMessage');
  const retryBtn = document.getElementById('retryBtn');
  const dismissErrorBtn = document.getElementById('dismissErrorBtn');

  const resultsSection = document.getElementById('resultsSection');
  const resultTopicTitle = document.getElementById('resultTopicTitle');
  const readingMeta = document.getElementById('readingMeta');
  const explanationBody = document.getElementById('explanationBody');
  const copyExplanationBtn = document.getElementById('copyExplanationBtn');
  const copyBtnLabel = document.getElementById('copyBtnLabel');
  const keyPointsList = document.getElementById('keyPointsList');
  const quizContainer = document.getElementById('quizContainer');
  const quizScoreBadge = document.getElementById('quizScoreBadge');
  const toggleAnswersBtn = document.getElementById('toggleAnswersBtn');
  const resetQuizBtn = document.getElementById('resetQuizBtn');
  const newTopicBtn = document.getElementById('newTopicBtn');

  const menuToggle = document.getElementById('menuToggle');
  const navLinks = document.getElementById('navLinks');
  const navLinkItems = Array.from(document.querySelectorAll('.nav-link'));

  // App State
  let isLoading = false;
  let lastTopic = '';
  let currentData = null;
  let selectedAnswers = [];
  let showAllAnswers = false;
  let loadingTimer = null;
  let copyResetTimer = null;

  /* ------------------------------------------
     UI Helpers
     ------------------------------------------ */
  function updateCharCount() {
    const len = topicInput.value.length;
    charCount.textContent = `${len} / ${MAX_TOPIC_LENGTH}`;
  }

  function showInputError(msg) {
    inputError.textContent = msg;
    inputWrapper.classList.remove('input-wrapper--invalid');
    // Force reflow so shake animation replays on repeated invalid submits
    void inputWrapper.offsetWidth;
    inputWrapper.classList.add('input-wrapper--invalid');
  }

  function clearInputError() {
    inputError.textContent = '';
    inputWrapper.classList.remove('input-wrapper--invalid');
  }

  function setLoadingState(active, topicText = '') {
    isLoading = active;
    explainBtn.disabled = active;
    clearBtn.disabled = active;
    topicInput.disabled = active;

    const chips = exampleTopics.querySelectorAll('.topic-chip');
    chips.forEach((chip) => {
      chip.disabled = active;
    });

    if (loadingTimer) {
      clearInterval(loadingTimer);
      loadingTimer = null;
    }

    if (active) {
      errorSection.classList.add('hidden');
      resultsSection.classList.add('hidden');
      loadingSection.classList.remove('hidden');

      loadingTitle.textContent = `Explaining "${topicText}"...`;
      let msgIdx = 0;
      loadingMessage.textContent = LOADING_MESSAGES[msgIdx];
      loadingTimer = setInterval(() => {
        msgIdx = (msgIdx + 1) % LOADING_MESSAGES.length;
        loadingMessage.textContent = LOADING_MESSAGES[msgIdx];
      }, 2400);

      loadingSection.scrollIntoView({ behavior: 'smooth', block: 'nearest' });
    } else {
      loadingSection.classList.add('hidden');
    }
  }

  function showErrorCard(title, message) {
    loadingSection.classList.add('hidden');
    resultsSection.classList.add('hidden');
    errorTitle.textContent = title;
    errorMessage.textContent = message;
    errorSection.classList.remove('hidden');
    errorSection.scrollIntoView({ behavior: 'smooth', block: 'nearest' });
  }

  function estimateReadTime(text) {
    const words = text.trim().split(/\s+/).filter(Boolean).length;
    const mins = Math.max(1, Math.round(words / 180));
    return `Beginner-friendly overview · ~${mins} min read`;
  }

  /* ------------------------------------------
     Server Health Check (no secret exposed)
     ------------------------------------------ */
  async function checkServerHealth() {
    try {
      const response = await fetch('/api/health', { cache: 'no-store' });
      if (!response.ok) throw new Error('Health check failed');
      const status = await response.json();

      apiStatusPill.classList.remove('status-pill--ready', 'status-pill--warn');
      if (status.configured) {
        apiStatusPill.classList.add('status-pill--ready');
        apiStatusText.textContent = 'AI Ready';
        setupBanner.classList.add('hidden');
      } else {
        apiStatusPill.classList.add('status-pill--warn');
        apiStatusText.textContent = 'API Key Needed';
        setupBanner.classList.remove('hidden');
      }
    } catch {
      apiStatusPill.classList.remove('status-pill--ready', 'status-pill--warn');
      apiStatusText.textContent = 'Server Offline';
    }
  }

  /* ------------------------------------------
     Rendering (100% safe DOM / textContent)
     ------------------------------------------ */
  function renderExplanation(data) {
    resultTopicTitle.textContent = data.topic || lastTopic;
    readingMeta.textContent = estimateReadTime(data.explanation || '');

    explanationBody.innerHTML = '';
    const paragraphs = String(data.explanation || '')
      .split(/\n\s*\n/)
      .map((p) => p.trim())
      .filter(Boolean);

    if (paragraphs.length === 0) {
      const p = document.createElement('p');
      p.textContent = data.explanation || '';
      explanationBody.appendChild(p);
    } else {
      paragraphs.forEach((paraText) => {
        const p = document.createElement('p');
        p.textContent = paraText;
        explanationBody.appendChild(p);
      });
    }
  }

  function renderKeyPoints(points) {
    keyPointsList.innerHTML = '';
    points.forEach((pointText, index) => {
      const li = document.createElement('li');
      li.className = 'key-point-item';

      const num = document.createElement('span');
      num.className = 'key-point-item__num';
      num.textContent = String(index + 1);

      const text = document.createElement('span');
      text.className = 'key-point-item__text';
      text.textContent = pointText;

      li.appendChild(num);
      li.appendChild(text);
      keyPointsList.appendChild(li);
    });
  }

  function updateQuizScore() {
    if (!currentData || !Array.isArray(currentData.quiz)) return;
    let score = 0;
    currentData.quiz.forEach((q, idx) => {
      if (selectedAnswers[idx] === q.correctIndex) {
        score += 1;
      }
    });
    quizScoreBadge.textContent = `Score: ${score} / ${currentData.quiz.length}`;
  }

  function renderQuiz() {
    if (!currentData || !Array.isArray(currentData.quiz)) return;
    quizContainer.innerHTML = '';

    currentData.quiz.forEach((item, qIdx) => {
      const card = document.createElement('div');
      card.className = 'quiz-card';

      const questionEl = document.createElement('p');
      questionEl.className = 'quiz-card__question';

      const qBadge = document.createElement('span');
      qBadge.className = 'quiz-card__qnum';
      qBadge.textContent = `Q${qIdx + 1}`;

      const qText = document.createElement('span');
      qText.textContent = item.question;

      questionEl.appendChild(qBadge);
      questionEl.appendChild(qText);
      card.appendChild(questionEl);

      const optionsGrid = document.createElement('div');
      optionsGrid.className = 'quiz-options';

      const userChoice = selectedAnswers[qIdx];
      const isAnswered = userChoice !== null && userChoice !== undefined;
      const shouldReveal = isAnswered || showAllAnswers;

      item.options.forEach((optText, optIdx) => {
        const btn = document.createElement('button');
        btn.type = 'button';
        btn.className = 'quiz-option';

        if (shouldReveal) {
          btn.classList.add('is-locked');
          if (optIdx === item.correctIndex) {
            btn.classList.add('is-correct');
          } else if (isAnswered && optIdx === userChoice) {
            btn.classList.add('is-wrong');
          }
        }

        const letter = document.createElement('span');
        letter.className = 'quiz-option__letter';
        letter.textContent = LETTERS[optIdx] || String(optIdx + 1);

        const label = document.createElement('span');
        label.textContent = optText;

        btn.appendChild(letter);
        btn.appendChild(label);

        btn.addEventListener('click', () => {
          if (selectedAnswers[qIdx] !== null || showAllAnswers) return;
          selectedAnswers[qIdx] = optIdx;
          updateQuizScore();
          renderQuiz();
        });

        optionsGrid.appendChild(btn);
      });

      card.appendChild(optionsGrid);

      if (shouldReveal) {
        const feedback = document.createElement('div');
        feedback.className = 'quiz-feedback';
        const title = document.createElement('strong');
        const body = document.createElement('span');
        const correctLetter = LETTERS[item.correctIndex] || '';

        if (isAnswered && userChoice === item.correctIndex) {
          feedback.classList.add('quiz-feedback--correct');
          title.textContent = `Correct! (${correctLetter})`;
        } else if (isAnswered && userChoice !== item.correctIndex) {
          feedback.classList.add('quiz-feedback--wrong');
          title.textContent = `Not quite — the correct answer is ${correctLetter}: ${item.options[item.correctIndex]}`;
        } else {
          title.textContent = `Correct Answer (${correctLetter}): ${item.options[item.correctIndex]}`;
        }

        body.textContent = item.explanation;
        feedback.appendChild(title);
        feedback.appendChild(body);
        card.appendChild(feedback);
      }

      quizContainer.appendChild(card);
    });

    toggleAnswersBtn.textContent = showAllAnswers ? 'Hide Answers' : 'Show All Answers';
    updateQuizScore();
  }

  function renderResults(data) {
    currentData = data;
    selectedAnswers = Array(data.quiz.length).fill(null);
    showAllAnswers = false;

    renderExplanation(data);
    renderKeyPoints(data.keyPoints);
    renderQuiz();

    errorSection.classList.add('hidden');
    resultsSection.classList.remove('hidden');
    resultsSection.scrollIntoView({ behavior: 'smooth', block: 'start' });
  }

  /* ------------------------------------------
     API Call
     ------------------------------------------ */
  async function explainTopic(rawTopic) {
    const topic = String(rawTopic || '').trim();
    clearInputError();

    if (!topic) {
      showInputError('Please enter an academic topic first (or click an example below).');
      topicInput.focus();
      return;
    }

    if (topic.length < 2) {
      showInputError('Please enter a topic with at least 2 characters.');
      topicInput.focus();
      return;
    }

    if (topic.length > MAX_TOPIC_LENGTH) {
      showInputError(`Please keep your topic under ${MAX_TOPIC_LENGTH} characters.`);
      topicInput.focus();
      return;
    }

    if (isLoading) return;
    lastTopic = topic;
    setLoadingState(true, topic);

    try {
      const response = await fetch('/api/explain', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ topic })
      });

      let payload = null;
      try {
        payload = await response.json();
      } catch {
        payload = null;
      }

      if (!response.ok) {
        const msg =
          (payload && payload.error) ||
          'We could not generate an explanation right now. Please try again.';
        const code = payload && payload.code;

        let title = 'Unable to Generate Explanation';
        if (code === 'MISSING_API_KEY') {
          title = 'Gemini API Key Not Configured';
          checkServerHealth();
        } else if (code === 'INVALID_API_KEY') {
          title = 'Invalid Gemini API Key';
        } else if (code === 'RATE_LIMIT') {
          title = 'Too Many Requests Right Now';
        }

        setLoadingState(false);
        showErrorCard(title, msg);
        return;
      }

      if (
        !payload ||
        !payload.explanation ||
        !Array.isArray(payload.keyPoints) ||
        !Array.isArray(payload.quiz)
      ) {
        setLoadingState(false);
        showErrorCard(
          'Unexpected Response',
          'The server returned an incomplete response. Please click Try Again.'
        );
        return;
      }

      setLoadingState(false);
      renderResults(payload);
    } catch {
      setLoadingState(false);
      showErrorCard(
        'Connection Error',
        'Could not reach the local server. Make sure the AI Topic Explainer server is running and try again.'
      );
    }
  }

  /* ------------------------------------------
     Event Listeners
     ------------------------------------------ */
  explainForm.addEventListener('submit', (event) => {
    event.preventDefault();
    explainTopic(topicInput.value);
  });

  topicInput.addEventListener('input', () => {
    updateCharCount();
    if (inputError.textContent) {
      clearInputError();
    }
  });

  clearBtn.addEventListener('click', () => {
    topicInput.value = '';
    updateCharCount();
    clearInputError();
    lastTopic = '';
    currentData = null;
    selectedAnswers = [];
    showAllAnswers = false;
    loadingSection.classList.add('hidden');
    errorSection.classList.add('hidden');
    resultsSection.classList.add('hidden');
    copyBtnLabel.textContent = 'Copy';
    topicInput.focus();
  });

  exampleTopics.addEventListener('click', (event) => {
    const chip = event.target.closest('.topic-chip');
    if (!chip || isLoading) return;
    const topic = chip.dataset.topic || chip.textContent.trim();
    topicInput.value = topic;
    updateCharCount();
    clearInputError();
    explainTopic(topic);
  });

  retryBtn.addEventListener('click', () => {
    const topicToRetry = lastTopic || topicInput.value;
    explainTopic(topicToRetry);
  });

  dismissErrorBtn.addEventListener('click', () => {
    errorSection.classList.add('hidden');
    topicInput.focus();
  });

  newTopicBtn.addEventListener('click', () => {
    topicInput.scrollIntoView({ behavior: 'smooth', block: 'center' });
    setTimeout(() => {
      topicInput.focus();
      topicInput.select();
    }, 350);
  });

  toggleAnswersBtn.addEventListener('click', () => {
    if (!currentData) return;
    showAllAnswers = !showAllAnswers;
    renderQuiz();
  });

  resetQuizBtn.addEventListener('click', () => {
    if (!currentData) return;
    selectedAnswers = Array(currentData.quiz.length).fill(null);
    showAllAnswers = false;
    renderQuiz();
  });

  copyExplanationBtn.addEventListener('click', async () => {
    if (!currentData) return;
    const pointsText = currentData.keyPoints
      .map((pt, i) => `${i + 1}. ${pt}`)
      .join('\n');
    const textToCopy = `${currentData.topic}\n\nSimple Explanation:\n${currentData.explanation}\n\n5 Key Points:\n${pointsText}`;

    try {
      if (navigator.clipboard && navigator.clipboard.writeText) {
        await navigator.clipboard.writeText(textToCopy);
      } else {
        const helper = document.createElement('textarea');
        helper.value = textToCopy;
        helper.style.position = 'fixed';
        helper.style.opacity = '0';
        document.body.appendChild(helper);
        helper.select();
        document.execCommand('copy');
        document.body.removeChild(helper);
      }
      copyBtnLabel.textContent = 'Copied!';
    } catch {
      copyBtnLabel.textContent = 'Copy Failed';
    }

    if (copyResetTimer) clearTimeout(copyResetTimer);
    copyResetTimer = setTimeout(() => {
      copyBtnLabel.textContent = 'Copy';
    }, 2000);
  });

  // Mobile Menu Toggle
  menuToggle.addEventListener('click', () => {
    const isOpen = navLinks.classList.toggle('is-open');
    menuToggle.setAttribute('aria-expanded', String(isOpen));
  });

  navLinkItems.forEach((link) => {
    link.addEventListener('click', () => {
      navLinks.classList.remove('is-open');
      menuToggle.setAttribute('aria-expanded', 'false');
    });
  });

  // Active Navbar Highlight on Scroll
  const sections = ['home', 'how-it-works', 'about']
    .map((id) => document.getElementById(id))
    .filter(Boolean);

  function updateActiveNav() {
    const scrollPos = window.scrollY + 140;
    let activeId = 'home';
    sections.forEach((section) => {
      if (section.offsetTop <= scrollPos) {
        activeId = section.id;
      }
    });
    navLinkItems.forEach((link) => {
      const target = link.getAttribute('href').replace('#', '');
      link.classList.toggle('active', target === activeId);
    });
  }

  window.addEventListener('scroll', updateActiveNav, { passive: true });

  // Initialize
  updateCharCount();
  checkServerHealth();
})();
